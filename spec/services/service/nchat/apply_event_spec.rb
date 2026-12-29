# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::ApplyEvent do
  let(:email)        { 'maria@example.com' }
  let(:organization) { create(:organization, idcaixa: '122') }

  before { Setting.set('nchat_integration', true) }

  def apply(event)
    described_class.execute(event:)
  end

  def person_event(kind, account_id = 122, **)
    create(:nchat_event, kind:, account_id:, account_name: "Account #{account_id}", email:, **)
  end

  def added(...)
    person_event('account_user_created', ...)
  end

  def removed(...)
    person_event('account_user_deleted', ...)
  end

  def person
    Nchat::Lookup.user(email)
  end

  def create_person(created_by_integration: false)
    create(:customer, email:, organization:).tap { create(:nchat_profile, user: it, created_by_integration:) }
  end

  describe 'result' do
    it 'stores an applied event with the user it was about', :aggregate_failures do
      event = added
      apply(event)

      expect(person).to be_present
      expect(event.reload).to have_attributes(status: 'applied', reason: nil, attempts: 0, user_id: person.id)
    end

    it 'stores an event to be reviewed with its reason and the user it was about' do
      user  = create_person
      event = removed
      apply(event)

      expect(event.reload).to have_attributes(
        status:  'review',
        reason:  'The person existed before this integration and may belong to another account.',
        user_id: user.id,
      )
    end

    it 'stores an ignored event with its reason' do
      event = removed
      apply(event)

      expect(event.reload).to have_attributes(status: 'ignored', reason: 'No user with this email address exists.')
    end

    it 'applies the events of an account', :aggregate_failures do
      apply(create(:nchat_event, :account, kind: 'account_created'))
      expect(Nchat::Lookup.organization(122)).to be_active

      apply(create(:nchat_event, :account, kind: 'account_deleted'))
      expect(Nchat::Lookup.organization(122)).not_to be_active
    end

    it 'changes nothing if the event was applied since it was loaded' do
      create_person
      event = removed
      stale = Nchat::Event.find(event.id)
      apply(event)

      travel 1.minute

      expect { apply(stale) }.not_to change { [event.reload.attributes, person.attributes, Nchat::Membership.all.map(&:attributes)] }
    end

    (Nchat::Event::STATUSES - ['pending']).each do |status|
      it "does not apply an event which is #{status}", :aggregate_failures do
        event = added(status:, reason: 'As before')

        expect { apply(event) }.not_to change { event.reload.attributes }
        expect(person).to be_nil
      end
    end

    it 'leaves the event pending while the integration is turned off', :aggregate_failures do
      event = added
      switch_nchat_off_elsewhere

      expect { apply(event) }.not_to change { event.reload.attributes }
      expect(person).to be_nil
    end

    it 'ignores an event superseded by a newer one', :aggregate_failures do
      event = added
      removed(status: 'applied')
      apply(event)

      expect(event.reload).to have_attributes(status: 'ignored', reason: 'A newer event for the same person or account was already processed.')
      expect(person).to be_nil
    end
  end

  describe 'author' do
    let(:admin) { create(:admin) }

    # Without a current user, the history would name the admin who changed the organization last.
    it 'is the system in the history of a deactivated organization', :aggregate_failures do
      UserInfo.with_user_id(admin.id) { organization.update!(note: 'Changed') }
      apply(create(:nchat_event, :account, kind: 'account_deleted'))

      expect(organization.reload).to have_attributes(active: false, updated_by_id: 1)
      expect(History.list('Organization', organization.id)).to include(
        include('attribute' => 'note', 'created_by_id' => admin.id),
        include('attribute' => 'active', 'value_to' => 'false', 'created_by_id' => 1),
      )
    end

    it 'is the system for what is created, whoever is the current user', :aggregate_failures do
      UserInfo.with_user_id(admin.id) do
        apply(added)

        expect(UserInfo.current_user_id).to eq(admin.id)
      end

      expect(person).to have_attributes(created_by_id: 1, updated_by_id: 1)
      expect(person.organization).to have_attributes(created_by_id: 1, updated_by_id: 1)
    end
  end

  describe 'error in the middle of a rule' do
    it 'leaves neither the user nor the organization, and the event pending', :aggregate_failures do
      event = added
      allow_any_instance_of(Nchat::Membership).to receive(:update!).and_raise('Boom')

      expect { apply(event) }
        .to raise_error('Boom')
        .and not_change(User, :count)
        .and not_change(Organization, :count)
        .and(not_change { Nchat::Event.find(event.id).attributes })
    end

    # With only the membership ended, the next attempt would find the person outside of the organization.
    it 'does not end the membership without deactivating the user, so that the next attempt still does', :aggregate_failures do
      user   = create_person(created_by_integration: true)
      event  = removed
      errors = ['Boom']
      allow_any_instance_of(User).to receive(:nchat_deactivate!).and_wrap_original do |original|
        raise errors.pop if errors.any?

        original.call
      end

      expect { apply(event) }.to raise_error('Boom').and not_change(Nchat::Membership, :count)
      expect(event.reload.status).to eq('pending')

      apply(event)

      expect(event.reload.status).to eq('applied')
      expect(user.reload).to have_attributes(active: false, nchat_deactivated?: true)
      expect(user.nchat_memberships.pluck(:state)).to eq(['ended'])
    end
  end

  # The threads of the workers are reused, so nothing may stay behind for the next job.
  describe 'announcement of the changes' do
    let(:deliveries) { [] }

    before do
      allow(Sessions).to receive(:deliver_many) do |messages|
        deliveries << { open_transactions:, events: messages.map { it[:data][:event] } }
      end
    end

    def open_transactions
      ActiveRecord::Base.connection.open_transactions
    end

    def expect_empty_buffers
      expect(EventBuffer.list('transaction')).to be_empty
      expect(PushMessages).not_to be_enabled
    end

    it 'reaches the clients at once, after the commit', :aggregate_failures do
      apply(added)

      expect(deliveries).to contain_exactly(open_transactions:, events: include('User:create', 'Organization:create'))
      expect_empty_buffers
    end

    it 'reaches the transaction backends', :aggregate_failures, performs_jobs: true do
      expect { apply(added) }
        .to have_enqueued_job(TransactionJob).with(include(object: 'User', type: 'create'), anything).once
        .and have_enqueued_job(TransactionJob).with(include(object: 'Organization', type: 'create'), anything).once
      expect_empty_buffers
    end

    it 'does not happen after an error of the rule', :aggregate_failures, performs_jobs: true do
      allow_any_instance_of(Nchat::Membership).to receive(:update!).and_raise('Boom')

      expect { apply(added) }.to raise_error('Boom')
      expect(deliveries).to be_empty
      expect(TransactionJob).not_to have_been_enqueued
      expect_empty_buffers
    end

    it 'does not happen after an error of the database, which is raised as it is', :aggregate_failures, performs_jobs: true do
      allow_any_instance_of(Nchat::Membership).to receive(:update!).and_wrap_original do |original, **attributes|
        original.call(**attributes, started_at: nil)
      end

      expect { apply(added) }.to raise_error(ActiveRecord::NotNullViolation)
      expect(deliveries).to be_empty
      expect(TransactionJob).not_to have_been_enqueued
      expect_empty_buffers
    end
  end

  describe 'events to be reviewed' do
    let(:closed_review) { have_attributes(status: 'ignored', reason: 'A newer event for this person was applied.') }
    let(:open_review)   { have_attributes(status: 'review') }

    let(:review) { removed.tap { apply(it) } }

    before { create_person }

    it 'are closed when the person is added to another account', :aggregate_failures do
      expect(review.reload).to open_review

      event = added(134)
      apply(event)

      expect(event.reload.status).to eq('applied')
      expect(review.reload).to closed_review
    end

    it 'are closed by an event which arrived before them and is applied after them', :aggregate_failures do
      event = added(134)
      expect(review.reload).to open_review

      apply(event)

      expect(event.reload.status).to eq('applied')
      expect(review.reload).to closed_review
    end

    it 'stay open if the same event is repeated', :aggregate_failures do
      expect(review.reload).to open_review

      repeated = removed
      apply(repeated)

      expect(repeated.reload).to have_attributes(status: 'ignored', reason: 'The person does not belong to this organization.')
      expect(review.reload).to open_review
    end

    it 'are replaced by the one of a new removal after the person came back', :aggregate_failures do
      expect(review.reload).to open_review

      apply(added)
      expect(review.reload).to closed_review

      last = removed
      apply(last)

      expect(last.reload).to open_review
      expect(review.reload).to closed_review
    end

    it 'are replaced by the one of another organization, added by hand', :aggregate_failures do
      expect(review.reload).to open_review

      person.update!(organization_ids: [create(:organization, idcaixa: '134').id])
      last = removed(134)
      apply(last)

      expect(last.reload).to open_review
      expect(review.reload).to closed_review
    end

    it 'stay open if another person is added or the account is removed', :aggregate_failures do
      expect(review.reload).to open_review

      # Has no user, just like the event of an account.
      without_user = create(:nchat_event, status: 'review', email: 'third@example.com')
      events       = [
        create(:nchat_event, account_id: 134, email: 'other@example.com'),
        create(:nchat_event, :account, kind: 'account_deleted'),
      ]
      events.each { apply(it) }

      expect(events.map { it.reload.status }).to eq(%w[applied applied])
      expect([review.reload, without_user.reload]).to all(open_review)
    end
  end

  # The jobs of two events may run in any order, and who has access at the end must not depend on it.
  describe 'order of processing' do
    # The block creates the events in the order of arrival. Undoes everything, to be called again.
    def result_of(order)
      result = nil

      ActiveRecord::Base.transaction(requires_new: true) do
        yield.public_send(order).each { apply(it) }
        result = { active: person&.active, accounts: person ? accounts_of(person) : [] }

        raise ActiveRecord::Rollback
      end

      result
    end

    def accounts_of(user)
      Organization.where(id: Nchat::Affiliation.new(user).current_organization_ids).pluck(:idcaixa)
    end

    shared_examples 'ending the same in both orders' do |arrival, accounts:, inactive: nil|
      it "ends in #{accounts} after #{arrival.map { it.join(' ') }.join(', ')}, with #{inactive || 'none'} inactive", :aggregate_failures do
        create_person(created_by_integration:)
        create(:organization, idcaixa: '134')
        Organization.find_by!(idcaixa: inactive).update!(active: false) if inactive

        # Without an account, only a person who existed before keeps the access, until somebody decides.
        expected = { active: accounts.any? || !created_by_integration, accounts: }

        expect(result_of(:itself)  { arrival.map { public_send(*it) } }).to eq(expected)
        expect(result_of(:reverse) { arrival.map { public_send(*it) } }).to eq(expected)
      end
    end

    { 'a person of account 122 created by the integration' => true, 'a person of account 122 who existed before' => false }.each do |text, created_by_integration|
      context "with #{text}" do
        let(:created_by_integration) { created_by_integration }

        include_examples 'ending the same in both orders', [[:added, 122], [:removed, 122]], accounts: []
        include_examples 'ending the same in both orders', [[:added, 122], [:removed, 122]], accounts: [], inactive: '122'
        include_examples 'ending the same in both orders', [[:removed, 122], [:added, 122]], accounts: ['122']
        include_examples 'ending the same in both orders', [[:removed, 122], [:added, 122]], accounts: [], inactive: '122'
        include_examples 'ending the same in both orders', [[:added, 134], [:removed, 122]], accounts: ['134']
        include_examples 'ending the same in both orders', [[:added, 134], [:removed, 122]], accounts: ['134'], inactive: '122'
        include_examples 'ending the same in both orders', [[:added, 134], [:removed, 122]], accounts: [], inactive: '134'
        include_examples 'ending the same in both orders', [[:removed, 122], [:added, 134]], accounts: ['134']
        include_examples 'ending the same in both orders', [[:removed, 122], [:added, 134]], accounts: ['134'], inactive: '122'
        include_examples 'ending the same in both orders', [[:removed, 122], [:added, 134]], accounts: [], inactive: '134'
      end
    end

    it 'leaves a new person who enters and leaves an account without access', :aggregate_failures do
      expect(result_of(:itself)  { [added, removed] }).to eq(active: false, accounts: [])
      expect(result_of(:reverse) { [added, removed] }).to eq(active: nil, accounts: [])
    end

    it 'gives access to a new person whose removal arrived before the entry', :aggregate_failures do
      expect(result_of(:itself)  { [removed, added] }).to eq(active: true, accounts: ['122'])
      expect(result_of(:reverse) { [removed, added] }).to eq(active: true, accounts: ['122'])
    end

    shared_examples 'leaving no active organization of a removed account' do
      { 'the order of arrival' => :itself, 'the inverse order' => :reverse }.each do |text, order|
        it "leaves none active in #{text}", :aggregate_failures do
          events = [
            create(:nchat_event, :account, kind: 'account_deleted'),
            create(:nchat_event, :account, kind: 'account_created'),
          ]
          events.public_send(order).each { apply(it) }

          expect(events.map { it.reload.status }).not_to include('pending')
          expect(Organization.where(idcaixa: '122', active: true)).to be_empty
        end
      end
    end

    context 'with an account which is removed and then created' do
      include_examples 'leaving no active organization of a removed account'

      context 'when its organization exists' do
        before { organization }

        include_examples 'leaving no active organization of a removed account'
      end
    end
  end
end
