# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::PersonRemoved do
  subject(:outcome) { described_class.execute(event:) }

  let(:email)         { 'maria@example.com' }
  let(:event)         { create(:nchat_event, kind: 'account_user_deleted', email:) }
  let!(:organization) { create(:organization, idcaixa: '122') }

  def membership(user, organization)
    Nchat::Membership.find_by(user:, organization:)
  end

  # Every row the integration could reach, read past the models and their caches.
  def snapshot
    %w[users organizations organizations_users roles_users nchat_memberships nchat_profiles].index_with do |table|
      ActiveRecord::Base.connection.select_rows("SELECT * FROM #{table}").sort_by(&:to_s)
    end
  end

  shared_examples 'ignoring the event' do |reason|
    it 'changes nothing and tells why', :aggregate_failures do
      expect { outcome }.not_to change { snapshot }
      expect(outcome).to eq(Nchat::Outcome.ignored(reason))
    end
  end

  context 'when the person is in another current organization' do
    let(:other) { create(:organization, idcaixa: '134') }
    let(:user)  { create(:customer, email:, organization:, organizations: [other]) }

    before do
      create(:nchat_profile, user:, created_by_integration: true)
      create(:nchat_membership, user:, organization:)
    end

    it 'takes only this organization from the user, who stays active', :aggregate_failures do
      create(:nchat_membership, user:, organization: other)

      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: true, organization_id: other.id, organization_ids: [])
      expect(membership(user, organization)).to have_attributes(state: 'left', ended_at: be_present)
      expect(membership(user, other)).to have_attributes(state: 'active', ended_at: nil)
      expect(user.nchat_profile.reload.deactivated_at).to be_nil
      expect(event.user).to eq(user)
    end

    it 'does the same if the other one was added by hand', :aggregate_failures do
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: true, organization_id: other.id, organization_ids: [])
    end

    it 'does the same with a person who existed before', :aggregate_failures do
      user.nchat_profile.update!(created_by_integration: false)

      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: true, organization_id: other.id, organization_ids: [])
      expect(membership(user, organization)).to have_attributes(state: 'left', ended_at: be_present)
    end

    it 'does the same if this organization is already inactive', :aggregate_failures do
      organization.update!(active: false)

      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: true, organization_id: other.id, organization_ids: [])
      expect(membership(user, organization)).to have_attributes(state: 'left', ended_at: be_present)
    end

    it 'does not count one which was ended', :aggregate_failures do
      create(:nchat_membership, user:, organization: other, state: 'ended', ended_at: 1.day.ago)

      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: false, organization_id: organization.id, organization_ids: [other.id])
    end
  end

  context 'when it was the last organization of a person created by the integration' do
    let!(:user) { create(:customer, email:, organization:, password: 'SOme-pass1') }

    before do
      create(:nchat_profile, user:, created_by_integration: true)
      create(:nchat_membership, user:, organization:)
    end

    it 'deactivates the user and changes nothing else about them', :aggregate_failures do
      travel 1.minute

      expect { outcome }.not_to change { user.reload.attributes.except('active', 'updated_at') }
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: false, email:, organization_id: organization.id, organization_ids: [])
      expect(event.user).to eq(user)
    end

    it 'ends the membership and marks the deactivation as its own', :aggregate_failures do
      outcome

      expect(membership(user, organization)).to have_attributes(state: 'ended', ended_at: be_present)
      expect(user.nchat_profile.reload).to have_attributes(created_by_integration: true, deactivated_at: be_present)
    end

    it 'marks only its own save of the user', :aggregate_failures do
      outcome
      event.user.update!(active: true)

      expect(user.nchat_profile.reload.deactivated_at).to be_nil
    end

    it 'keeps the organization of the tickets', :aggregate_failures do
      Setting.set('ticket_organization_reassignment', true)
      ticket = create(:ticket, customer: user, organization:)
      outcome

      expect(user.reload.active).to be(false)
      expect(ticket.reload.organization_id).to eq(organization.id)

      ticket.update!(title: 'Changed')

      expect(ticket.reload.organization_id).to eq(organization.id)
    end

    it 'closes the open sessions of the user only', :aggregate_failures do
      session       = create(:active_session, user:)
      other_session = create(:active_session, user: create(:customer, organization:))
      outcome

      expect(ActiveRecord::SessionStore::Session).not_to exist(session.id)
      expect(ActiveRecord::SessionStore::Session).to exist(other_session.id)
    end

    it 'leaves the event to be saved by the caller', :aggregate_failures do
      outcome

      expect(event).to have_changes_to_save
      expect(event.reload).to have_attributes(status: 'pending', user_id: nil)
    end

    it 'ignores the repeated event' do
      described_class.execute(event:)

      expect(outcome).to eq(Nchat::Outcome.ignored('The person does not belong to this organization.'))
    end
  end

  context 'when it was the last organization of a person who existed before' do
    let!(:user)  { create(:customer, email:, organization:) }
    let(:review) { Nchat::Outcome.review('The person existed before this integration and may belong to another account.') }

    it 'ends the membership and leaves the user to be reviewed', :aggregate_failures do
      expect { outcome }.not_to change { user.reload.attributes }
      expect(outcome).to eq(review)
      expect(user.reload.active).to be(true)
      expect(membership(user, organization)).to have_attributes(state: 'ended', ended_at: be_present)
      expect(event.user).to eq(user)
    end

    it 'does the same with a profile which does not come from the creation' do
      create(:nchat_profile, user:, created_by_integration: false)

      expect(outcome).to eq(review)
    end
  end

  context 'when somebody took the organization of another account from the user' do
    let(:other) { create(:organization, idcaixa: '134') }
    let!(:user) { create(:customer, email:, organization:) }

    before do
      create(:nchat_profile, user:, created_by_integration: true)
      [organization, other].each { create(:nchat_membership, user:, organization: it) }
    end

    def leave_other
      described_class.execute(event: create(:nchat_event, kind: 'account_user_deleted', email:, account_id: 134))
    end

    it 'leaves the user to be reviewed, as the person is still in that account', :aggregate_failures do
      expect { outcome }.not_to change { user.reload.attributes }
      expect(outcome).to eq(Nchat::Outcome.review('The person is still in another account, whose organization was removed from the user.'))
      expect(user.reload.active).to be(true)
      expect(membership(user, organization)).to have_attributes(state: 'ended', ended_at: be_present)
      expect(membership(user, other)).to have_attributes(state: 'active', ended_at: nil)
    end

    it 'deactivates the user once the person leaves that account too', :aggregate_failures do
      described_class.execute(event:)

      expect(leave_other).to eq(Nchat::Outcome.applied)
      expect(membership(user, other)).to have_attributes(state: 'left', ended_at: be_present)
      expect(user.reload).to have_attributes(active: false, organization_id: organization.id, organization_ids: [])
      expect(user.nchat_profile.reload.deactivated_at).to be_present
    end

    it 'ends only the membership if the person leaves that account first', :aggregate_failures do
      expect { expect(leave_other).to eq(Nchat::Outcome.applied) }.not_to change { user.reload.attributes }
      expect(membership(user, other)).to have_attributes(state: 'left', ended_at: be_present)
      expect(membership(user, organization).state).to eq('active')

      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload.active).to be(false)
    end

    it 'deactivates the user who has no organization left', :aggregate_failures do
      membership(user, other).destroy!
      user.update!(organization: nil)

      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(active: false, organization_id: nil)
      expect(membership(user, organization)).to have_attributes(state: 'left', ended_at: be_present)
    end
  end

  context 'when the user is already inactive' do
    let(:other) { create(:organization) }
    let!(:user) { create(:customer, email:, active: false, organization:, organizations: [other]) }

    [true, false].each do |created_by_integration|
      it "only ends the membership with created_by_integration #{created_by_integration}", :aggregate_failures do
        profile = create(:nchat_profile, user:, created_by_integration:)

        expect { outcome }.not_to change { [user.reload.attributes, user.organization_ids, profile.reload.attributes] }
        expect(outcome).to eq(Nchat::Outcome.applied)
        expect(membership(user, organization)).to have_attributes(state: 'ended', ended_at: be_present)
      end
    end
  end

  context 'when the user is not in this organization' do
    before do
      user = create(:customer, email:, organization: create(:organization))
      create(:nchat_profile, user:, created_by_integration: true)
    end

    include_examples 'ignoring the event', 'The person does not belong to this organization.'
  end

  context 'when there is no organization of this account' do
    before do
      organization.update!(idcaixa: '1220')
      create(:nchat_profile, user: create(:customer, email:, organization:), created_by_integration: true)
    end

    include_examples 'ignoring the event', 'No organization with this account ID exists.'
  end

  describe 'protected person' do
    shared_examples 'ignoring a protected person' do
      include_examples 'ignoring the event', 'Protected person (internal email, agent or admin).'
    end

    context 'with an internal email address' do
      let(:email) { 'ana@newbyte.net.br' }

      include_examples 'ignoring a protected person'

      context 'when a customer has it' do
        before { create(:nchat_profile, user: create(:customer, email:, organization:), created_by_integration: true) }

        include_examples 'ignoring a protected person'
      end
    end

    context 'with an agent' do
      before { create(:nchat_profile, user: create(:agent, email:, organization:), created_by_integration: true) }

      include_examples 'ignoring a protected person'
    end
  end

  describe 'unrelated event' do
    before do
      others = create_list(:customer, 60, organization:)
      others.first(20).each do |user|
        create(:nchat_profile, user:, created_by_integration: true)
        create(:nchat_membership, user:, organization:)
      end

      create_list(:customer, 2, email: '', organization:).each do |user|
        create(:nchat_profile, user:, created_by_integration: true)
      end
    end

    context 'with an unknown email address' do
      include_examples 'ignoring the event', 'No user with this email address exists.'
    end

    ['', nil, '%', 'zammad.org', '*'].each do |unusable|
      context "with the email address #{unusable.inspect}" do
        let(:event) { build(:nchat_event, kind: 'account_user_deleted', email: unusable) }

        include_examples 'ignoring the event', 'No user with this email address exists.'
      end
    end

    context 'with an email address of two users' do
      before do
        Setting.set('user_email_multiple_use', true)

        create_list(:customer, 2, email:, organization:).each do |user|
          create(:nchat_profile, user:, created_by_integration: true)
        end
      end

      it 'fails without changing anything' do
        expect { outcome }
          .to raise_error(Nchat::UnresolvableError, 'More than one user has this email address.')
          .and(not_change { snapshot })
      end
    end
  end
end
