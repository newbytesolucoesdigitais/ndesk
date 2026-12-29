# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

# The acceptance criteria of docs/plans/2026-12-28-contas-nchat-design.md, section 11. Everything happens through
# HTTP and the jobs; the database is only read to see what came out of it.
RSpec.describe 'Integration NChat from end to end', performs_jobs: true, type: :request do
  let(:url)          { '/api/v1/integration/nchat' }
  let(:password)     { 'Example-Password-1' }
  let(:email)        { 'maria@example.com' }
  let(:admin)        { create(:admin, password:) }
  let(:organization) { create(:organization, name: 'Example Account', idcaixa: '122') }
  let(:other)        { create(:organization, name: 'Other Account', idcaixa: '134') }

  before { Setting.set('nchat_integration', true) }

  def deliver(body, token: Setting.get('nchat_token'))
    post url, params: body, headers: { 'X-NChat-Token' => token }.compact, as: :json
    perform_enqueued_jobs
  end

  def account_created(id: 122, name: 'Example Account')
    { event: 'account_created', id:, name: }
  end

  def account_deleted(id: 122)
    { event: 'account_deleted', id:, name: 'Example Account' }
  end

  def person_added(email: self.email, id: 122, account_name: 'Example Account')
    { event: 'account_user_created', account: { id:, name: account_name }, user: { id: 7, name: 'Maria Example', email: } }
  end

  def person_removed(email: self.email, id: 122)
    { event: 'account_user_deleted', account: { id:, name: 'Example Account' }, user: { id: 7, name: 'Maria Example', email: } }
  end

  def browser_of(user)
    open_session.tap do |browser|
      browser.post '/api/v1/signin', params: { username: user.login, password:, fingerprint: '123456789' }, as: :json
    end
  end

  def admin_browser
    @admin_browser ||= browser_of(admin)
  end

  def page_events
    admin_browser.get "#{url}/events", as: :json

    admin_browser.response.parsed_body['events']
  end

  def last_event
    page_events.max_by { it['id'] }
  end

  def admin_does(path, **params)
    admin_browser.post "#{url}/#{path}", params:, as: :json
    perform_enqueued_jobs

    admin_browser.response
  end

  def snapshot
    %w[users organizations tickets organizations_users roles_users nchat_memberships nchat_profiles].index_with do |table|
      ActiveRecord::Base.connection.select_all("SELECT * FROM #{table}").to_a.sort_by(&:to_s)
    end
  end

  # The IDs of the rows which are new, gone or different.
  def changed_ids(before, table)
    after = snapshot[table]

    ((before[table] - after) + (after - before[table])).pluck('id').uniq.sort
  end

  def maria
    User.find_by(email:)
  end

  # Somebody who only the integration knows, with a password of their own and a ticket.
  def known_person
    organization
    deliver(person_added)
    admin_browser.put "/api/v1/users/#{maria.id}", params: { password: }, as: :json

    maria
  end

  def ticket_of(user)
    create(:ticket, customer: user, organization: user.organization)
  end

  describe 'without email address or account ID' do
    person_events  = %i[person_removed person_added]
    account_events = %i[account_created account_deleted]

    # Enough users that a change to the wrong one would show.
    let!(:users) do
      create_list(:customer, 56, organization:) +
        create_list(:customer, 4, organization:, email: '')
    end

    def expect_rejected(body, reason)
      before = snapshot
      count  = users_of_the_database

      deliver(body)

      expect(response).to have_http_status(:unprocessable_content)
      expect(snapshot).to eq(before)
      expect(users_of_the_database).to eq(count)
      expect(last_event).to include('status' => 'rejected', 'reason' => reason)
    end

    def users_of_the_database
      User.reorder(:id).pluck(:id, :active, :email, :organization_id)
    end

    {
      'absent' => ->(user) { user.except(:email) },
      'null'   => ->(user) { user.merge(email: nil) },
      'empty'  => ->(user) { user.merge(email: '') },
      'blank'  => ->(user) { user.merge(email: '   ') },
    }.each do |text, change|
      person_events.each do |builder|
        it "critério 1: rejects #{builder} with the email address #{text} and changes nobody", :aggregate_failures do
          admin_browser
          body = send(builder, email: users.first.email)

          expect(User.count).to be >= 60
          expect_rejected(body.merge(user: change.call(body[:user])), 'The email address is missing or invalid.')
        end
      end
    end

    {
      'absent' => ->(account) { account.except(:id) },
      'null'   => ->(account) { account.merge(id: nil) },
      'empty'  => ->(account) { account.merge(id: '') },
    }.each do |text, change|
      person_events.each do |builder|
        it "critério 1: rejects #{builder} with the account ID #{text}", :aggregate_failures do
          admin_browser
          body = send(builder, email: users.first.email)

          expect_rejected(body.merge(account: change.call(body[:account])), 'The account ID is missing or invalid.')
        end
      end

      account_events.each do |builder|
        it "critério 1: rejects the account event #{builder} with the account ID #{text}", :aggregate_failures do
          admin_browser
          expect_rejected(change.call(send(builder)), 'The account ID is missing or invalid.')
        end
      end
    end
  end

  describe 'at most one record' do
    person_events = %i[person_added person_removed]

    let!(:colleagues) { create_list(:customer, 5, organization:) }

    before do
      other
      admin_browser
    end

    it 'critério 2: changes only the person of the event, and no organization', :aggregate_failures do
      person = known_person
      before = snapshot

      deliver(person_removed)

      expect(last_event).to include('status' => 'applied')
      expect(changed_ids(before, 'users')).to eq([person.id])
      expect(changed_ids(before, 'organizations')).to eq([])
      expect(before.values_at('organizations_users', 'roles_users', 'tickets')).to eq(snapshot.values_at('organizations_users', 'roles_users', 'tickets'))
      expect(colleagues.map { it.reload.active }).to all(be(true))
    end

    it 'critério 2: creates only the person of the event', :aggregate_failures do
      organization
      before = snapshot

      deliver(person_added)

      expect(changed_ids(before, 'users')).to eq([maria.id])
      # Zammad touches the organization of a new member, and changes nothing else in it.
      expect(changed_ids(before, 'organizations')).to eq([organization.id])
      expect(snapshot['organizations'].map { it.except('updated_at') }).to match_array(before['organizations'].map { it.except('updated_at') })
      expect(snapshot.values_at('organizations_users', 'tickets')).to eq(before.values_at('organizations_users', 'tickets'))
    end

    it 'critério 2: adds only the existing person of the event to the organization', :aggregate_failures do
      organization
      person = create(:customer, email:, organization: other)
      before = snapshot

      deliver(person_added)

      expect(changed_ids(before, 'users')).to eq([person.id])
      expect(changed_ids(before, 'organizations')).to eq([])
      expect(snapshot['organizations_users'] - before['organizations_users']).to eq([{ 'user_id' => person.id, 'organization_id' => organization.id }])
      expect(before['organizations_users'] - snapshot['organizations_users']).to eq([])
    end

    it 'critério 2: changes only the organization of the event, and no user', :aggregate_failures do
      before = snapshot

      deliver(account_deleted)

      expect(changed_ids(before, 'organizations')).to eq([organization.id])
      expect(changed_ids(before, 'users')).to eq([])
    end

    context 'with two users of the same address' do
      let!(:twins) do
        create_list(:customer, 2, organization:).each { it.update_columns(email:) }
      end

      person_events.each do |builder|
        it "critério 2: changes neither of them by #{builder}", :aggregate_failures do
          before = snapshot

          deliver(send(builder))

          expect(snapshot).to eq(before)
          expect(last_event).to include('status' => 'failed', 'reason' => 'More than one user has this email address.')
          expect(twins.map { it.reload.active }).to all(be(true))
        end
      end
    end

    context 'with two organizations of the same account ID' do
      before { create(:organization, idcaixa: '122') }

      {
        'account_created' => -> { account_created },
        'account_deleted' => -> { account_deleted },
        'person_added'    => -> { person_added },
        'person_removed'  => -> { person_removed(email: colleagues.first.email) },
      }.each do |text, body|
        it "critério 2: changes neither of them by #{text}", :aggregate_failures do
          before = snapshot

          deliver(instance_exec(&body))

          expect(snapshot).to eq(before)
          expect(last_event).to include('status' => 'failed', 'reason' => 'More than one organization has this account ID.')
        end
      end
    end
  end

  it 'critério 3: a new account of NChat appears as an organization with its ID', :aggregate_failures do
    admin_browser
    before = snapshot

    deliver(account_created(id: 987, name: 'Brand New Account'))

    created = Organization.find_by(idcaixa: '987')
    expect(changed_ids(before, 'organizations')).to eq([created.id])
    expect(changed_ids(before, 'users')).to eq([])
    admin_browser.get "/api/v1/organizations/#{created.id}", as: :json
    expect(admin_browser.response.parsed_body).to include('name' => 'Brand New Account', 'active' => true, 'idcaixa' => '987')
    expect(last_event).to include('kind' => 'account_created', 'status' => 'applied')
  end

  it 'critério 4: the same event received twice duplicates nothing', :aggregate_failures do
    admin_browser

    [account_created, person_added, person_removed, account_deleted].each do |body|
      deliver(body)
      before = snapshot

      deliver(body)

      expect(response).to have_http_status(:ok)
      expect(snapshot).to eq(before)
    end

    expect(Organization.where(idcaixa: '122').count).to eq(1)
    expect(User.where(email:).count).to eq(1)
    expect(page_events.pluck('status')).to all(be_in(%w[applied ignored]))
  end

  it 'critério 5: a person who arrives before the account is created in the right organization', :aggregate_failures do
    admin_browser

    deliver(person_added)

    organization = Organization.find_by(idcaixa: '122')
    expect(maria).to have_attributes(active: true, organization_id: organization.id)

    before = snapshot
    deliver(account_created)

    expect(snapshot).to eq(before)
    expect(last_event).to include('status' => 'applied')
  end

  it 'critério 6: new people of a renamed account still join the same organization', :aggregate_failures do
    deliver(account_created(name: 'Old Name'))
    deliver(person_added(account_name: 'New Name'))
    deliver(person_added(email: 'joao@example.com', account_name: 'Newer Name'))

    organizations = Organization.where(idcaixa: '122')
    expect(organizations.pluck(:name)).to eq(['Old Name'])
    expect(User.where(email: [email, 'joao@example.com']).pluck(:organization_id)).to eq([organizations.first.id] * 2)
  end

  describe 'leaving an account' do
    it 'critério 7: who is still in another account keeps the access', :aggregate_failures do
      person = known_person
      other
      deliver(person_added(id: 134))
      browser = browser_of(person)

      deliver(person_removed)

      browser.get '/api/v1/users/me', as: :json
      expect(browser.response).to have_http_status(:ok)
      expect(browser_of(person).response).to have_http_status(:created)
      expect(maria).to have_attributes(active: true, organization_id: other.id, organization_ids: [])
    end

    it 'critério 7: a known person who leaves the last account loses the access, and nothing else', :aggregate_failures do
      person  = known_person
      tickets = [ticket_of(person), ticket_of(person)]
      browser = browser_of(person)
      browser.get '/api/v1/users/me', as: :json
      expect(browser.response).to have_http_status(:ok)
      before = [maria.email, maria.organization_id, maria.organization_ids, tickets.map { it.reload.organization_id }]

      deliver(person_removed)

      browser.get '/api/v1/users/me', as: :json
      expect(browser.response).to have_http_status(:forbidden)
      expect(browser_of(person).response).to have_http_status(:unauthorized)
      expect(maria.active).to be(false)
      expect([maria.email, maria.organization_id, maria.organization_ids, tickets.map { it.reload.organization_id }]).to eq(before)
      expect(before.last).to eq([organization.id] * 2)
    end
  end

  describe 'leaving accounts after the support changed the organizations by hand' do
    let!(:person) { known_person }

    before do
      other
      deliver(person_added(id: 134))
      admin_browser.put "/api/v1/users/#{person.id}", params: { organization_ids: [] }, as: :json
    end

    it 'critério 7: who is still in the account of a removed organization keeps the access until somebody decides', :aggregate_failures do
      expect(maria.all_organization_ids).to eq([organization.id])

      deliver(person_removed)

      expect(maria.active).to be(true)
      expect(last_event).to include('status' => 'review', 'reason' => 'The person is still in another account, whose organization was removed from the user.')
    end

    it 'critério 7: loses the access after leaving that one too, and nothing is left to decide', :aggregate_failures do
      deliver(person_removed)
      deliver(person_removed(id: 134))

      expect(maria.active).to be(false)
      expect(page_events.pluck('status')).not_to include('review')
    end
  end

  describe 'after two users were merged' do
    it 'critério 11: who existed before is still not deactivated', :aggregate_failures do
      person = create(:customer, email:, organization:)
      deliver(person_added(email: 'other@example.com', id: 134))
      person.merge(User.find_by(email: 'other@example.com').id)

      [person_removed, person_removed(id: 134)].each do |body|
        deliver(body)

        expect(maria.active).to be(true)
        expect(last_event).to include('status' => 'review', 'reason' => 'The person existed before this integration and may belong to another account.')
      end
    end

    it 'critério 12: who the support deactivated stays deactivated', :aggregate_failures do
      duplicate = known_person
      deliver(person_removed)
      person = create(:customer, email: 'other@example.com')
      admin_browser.put "/api/v1/users/#{person.id}", params: { active: false }, as: :json
      person.reload.merge(duplicate.id)

      deliver(person_added(email: 'other@example.com', id: 134))

      expect(person.reload.active).to be(false)
      expect(last_event).to include('status' => 'ignored', 'reason' => 'The user was deactivated outside of this integration.')
    end
  end

  describe 'events which did not get through' do
    it 'critério 8: a failed one appears on the page and can be processed again', :aggregate_failures do
      duplicate = organization && create(:organization, idcaixa: '122')

      deliver(person_added)

      failed = last_event
      expect(failed).to include('status' => 'failed', 'reason' => 'More than one organization has this account ID.')
      expect(maria).to be_nil

      admin_browser.put "/api/v1/organizations/#{duplicate.id}", params: { idcaixa: '' }, as: :json
      expect(admin_does("events/#{failed['id']}/retry")).to have_http_status(:ok)

      expect(last_event).to include('id' => failed['id'], 'status' => 'applied', 'reason' => nil)
      expect(maria.organization_id).to eq(organization.id)
    end

    it 'critério 8: one which keeps failing is tried five times and then appears on the page', :aggregate_failures do
      # A failure of the database, which may pass by itself.
      allow_any_instance_of(Organization).to receive(:save!).and_raise(ActiveRecord::StatementInvalid, 'connection lost')

      deliver(account_created)
      10.times { perform_enqueued_jobs }

      expect(Nchat::Event.last.attempts).to eq(5)
      expect(last_event).to include('status' => 'failed')
      expect(Organization.where(idcaixa: '122')).to be_empty
    end

    it 'critério 8: one which is stuck goes back to the queue by itself', :aggregate_failures do
      allow(NchatEventJob).to receive(:perform_later).and_raise('The queue is down.')
      deliver(account_created)
      allow(NchatEventJob).to receive(:perform_later).and_call_original

      expect(response).to have_http_status(:ok)
      travel 11.minutes
      expect(last_event).to include('status' => 'pending', 'stalled' => true)

      # As the scheduler of the background services does.
      scheduler = Scheduler.find_by!(method: 'NchatEventsMaintenanceJob.perform_now')
      expect(scheduler).to have_attributes(active: true, period: 10.minutes)
      BackgroundServices::Service::ProcessScheduledJobs::JobExecutor.run(scheduler)
      perform_enqueued_jobs

      expect(last_event).to include('status' => 'applied', 'stalled' => false)
      expect(Organization.find_by(idcaixa: '122')).to be_present
    end
  end

  describe 'without the right token' do
    before do
      create(:customer, email:, organization:)
    end

    {
      'no token'     => nil,
      'an empty one' => '',
      'a wrong one'  => 'wrong',
    }.each do |text, token|
      it "critério 9: answers 401 and stores nothing with #{text}", :aggregate_failures do
        before = snapshot

        [account_created(id: 987), person_added, person_removed, account_deleted].each do |body|
          deliver(body, token:)

          expect(response).to have_http_status(:unauthorized)
        end

        expect(snapshot).to eq(before)
        expect(Nchat::Event.count).to eq(0)
      end
    end
  end

  describe 'protected people and passwords' do
    person_events = %i[person_added person_removed]

    before { admin_browser }

    def expect_untouched(body)
      before = snapshot

      deliver(body)

      expect(snapshot).to eq(before)
      expect(last_event).to include('status' => 'ignored', 'reason' => 'Protected person (internal email, agent or admin).')
    end

    it 'critério 10: never creates a person of the internal domain, nor an organization for them', :aggregate_failures do
      expect_untouched(person_added(email: 'somebody@newbyte.net.br', id: 987))
      expect(User.where(email: 'somebody@newbyte.net.br')).to be_empty
    end

    %i[agent admin].each do |role|
      person_events.each do |builder|
        it "critério 10: never changes an #{role} by #{builder}", :aggregate_failures do
          create(role, email:, organization:)

          expect_untouched(send(builder, email:))
        end
      end
    end

    it 'critério 10: never changes a person of the internal domain', :aggregate_failures do
      create(:customer, email: 'somebody@newbyte.net.br', organization:)

      expect_untouched(person_removed(email: 'somebody@newbyte.net.br'))
    end

    it 'critério 10: creates nobody if the signup role would make an agent', :aggregate_failures do
      organization
      # Zammad refuses to save this, so only an instance which already has it can reach the integration.
      Role.find_by(name: 'Agent').update_columns(default_at_signup: true)

      deliver(person_added)

      expect(maria).to be_nil
      expect(last_event).to include('status' => 'failed', 'reason' => 'The default signup role gives agent or admin permissions.')
    end

    it 'critério 10: no user is born with a password', :aggregate_failures do
      existing = User.pluck(:id)

      deliver(person_added)
      deliver(person_added(email: 'joao@example.com', id: 134))

      born = User.where.not(id: existing)
      expect(born.pluck(:email)).to contain_exactly(email, 'joao@example.com')
      expect(born.pluck(:password)).to all(be_blank)
      # Not a blank one: the developer backend of the test environment accepts it for a user without password.
      post '/api/v1/signin', params: { username: email, password:, fingerprint: '123456789' }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'a person who existed before' do
    let!(:person) { create(:customer, email:, password:, organization:) }

    before do
      admin_browser
      create_list(:customer, 3, organization:)
    end

    def expect_to_be_reviewed
      before = snapshot

      deliver(person_removed)

      expect(changed_ids(before, 'users')).to eq([])
      expect(maria).to have_attributes(active: true, organization_id: organization.id)
      expect(browser_of(person).response).to have_http_status(:created)
      expect(last_event).to include('status' => 'review', 'reason' => 'The person existed before this integration and may belong to another account.')
    end

    it 'critério 11: is not deactivated by leaving the last known account, and can be kept', :aggregate_failures do
      expect_to_be_reviewed
      before = snapshot

      expect(admin_does("events/#{last_event['id']}/resolve", decision: 'keep')).to have_http_status(:ok)

      expect(changed_ids(before, 'users')).to eq([])
      expect(last_event).to include('status' => 'ignored', 'reason' => 'Kept active by decision.')
    end

    it 'critério 11: is deactivated only by the decision on the page', :aggregate_failures do
      expect_to_be_reviewed
      browser = browser_of(person)
      before  = snapshot

      expect(admin_does("events/#{last_event['id']}/resolve", decision: 'deactivate')).to have_http_status(:ok)

      expect(changed_ids(before, 'users')).to eq([person.id])
      expect(maria.active).to be(false)
      browser.get '/api/v1/users/me', as: :json
      expect(browser.response).to have_http_status(:forbidden)
      expect(last_event).to include('status' => 'applied', 'decided_by' => admin.fullname)
    end
  end

  describe 'a person who comes back' do
    it 'critério 12: who the integration deactivated comes back with the same record', :aggregate_failures do
      person = known_person
      ticket = ticket_of(person)
      deliver(person_removed)
      expect(maria.active).to be(false)

      deliver(person_added)

      expect(User.where(email:).pluck(:id)).to eq([person.id])
      expect(maria).to have_attributes(active: true, organization_id: organization.id)
      expect(ticket.reload).to have_attributes(customer_id: person.id, organization_id: organization.id)
      expect(browser_of(person).response).to have_http_status(:created)
      expect(last_event).to include('status' => 'applied')
    end

    it 'critério 12: who the support deactivated stays deactivated', :aggregate_failures do
      person = known_person
      admin_browser.put "/api/v1/users/#{person.id}", params: { active: false }, as: :json
      before = snapshot

      deliver(person_added)

      expect(snapshot).to eq(before)
      expect(maria.active).to be(false)
      expect(browser_of(person).response).to have_http_status(:unauthorized)
      expect(last_event).to include('status' => 'ignored', 'reason' => 'The user was deactivated outside of this integration.')
    end

    it 'critério 12: who the support deactivated after the integration did stays deactivated', :aggregate_failures do
      person = known_person
      deliver(person_removed)
      admin_browser.put "/api/v1/users/#{person.id}", params: { active: true }, as: :json
      admin_browser.put "/api/v1/users/#{person.id}", params: { active: false }, as: :json
      expect(maria.active).to be(false)

      deliver(person_added)

      expect(maria.active).to be(false)
      expect(last_event).to include('status' => 'ignored', 'reason' => 'The user was deactivated outside of this integration.')
    end
  end

  it 'critério 13: a new primary organization moves no ticket, not even when it is saved later', :aggregate_failures do
    person = known_person
    other
    deliver(person_added(id: 134))
    group   = create(:group)
    agent   = create(:agent, password:, groups: [group])
    tickets = create_list(:ticket, 2, customer: maria, organization:, group:)

    deliver(person_removed)

    expect(maria.organization_id).to eq(other.id)
    expect(tickets.map { it.reload.organization_id }).to eq([organization.id] * 2)

    browser = browser_of(agent)
    browser.put "/api/v1/tickets/#{tickets.first.id}", params: { title: 'Saved after the change' }, as: :json
    expect(browser.response).to have_http_status(:ok)
    browser.post '/api/v1/ticket_articles', params: { ticket_id: tickets.last.id, body: 'Saved after the change', type: 'note' }, as: :json
    expect(browser.response).to have_http_status(:created)

    expect(tickets.first.reload).to have_attributes(title: 'Saved after the change', organization_id: organization.id)
    expect(tickets.last.reload).to have_attributes(organization_id: organization.id, article_count: 1)

    browser.post '/api/v1/tickets', params: { title: 'New one', group_id: group.id, customer_id: person.id, article: { body: 'x', type: 'note' } }, as: :json
    expect(browser.response).to have_http_status(:created)
    expect(Ticket.find(browser.response.parsed_body['id']).organization_id).to eq(other.id)
  end

  it 'critério 13: coming back through another account moves no old ticket either', :aggregate_failures do
    person = known_person
    other
    group  = create(:group)
    agent  = create(:agent, password:, groups: [group])
    ticket = create(:ticket, customer: person, organization:, group:)
    deliver(person_removed)
    deliver(person_added(id: 134))
    expect(maria).to have_attributes(active: true, organization_id: other.id, organization_ids: [])

    browser = browser_of(agent)
    browser.put "/api/v1/tickets/#{ticket.id}", params: { title: 'Saved after coming back' }, as: :json

    expect(browser.response).to have_http_status(:ok)
    expect(ticket.reload).to have_attributes(title: 'Saved after coming back', organization_id: organization.id)
  end
end
