# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::PersonAdded do
  subject(:outcome) { described_class.execute(event:) }

  let(:email)       { 'maria@example.com' }
  let(:person_name) { 'Maria da Silva' }
  let(:event)       { create(:nchat_event, kind: 'account_user_created', account_name: 'Pousada Sol', email:, person_name:) }

  def account_organization
    Nchat::Lookup.organization(122)
  end

  def person
    Nchat::Lookup.user(email)
  end

  def membership(organization)
    Nchat::Membership.find_by(user: person, organization:)
  end

  def records
    [User, Organization, Nchat::Membership, Nchat::Profile].map { |model| model.reorder(:id).map(&:attributes) }
  end

  shared_examples 'ignoring the event' do |reason|
    it 'changes nothing and tells why', :aggregate_failures do
      expect { outcome }.not_to change { records }
      expect(outcome).to eq(Nchat::Outcome.ignored(reason))
    end
  end

  describe 'organization' do
    it 'uses the one of the account', :aggregate_failures do
      organization = create(:organization, name: 'Old Name', idcaixa: '122')

      expect { outcome }.not_to change(Organization, :count)
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(person.organization).to eq(organization)
    end

    it 'creates it with the data of this event if the person arrives before the account', :aggregate_failures do
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(account_organization).to have_attributes(name: 'Pousada Sol', active: true)
      expect(person.organization).to eq(account_organization)
    end

    context 'when it is inactive' do
      before { create(:organization, idcaixa: '122', active: false) }

      include_examples 'ignoring the event', 'The organization is inactive.'

      context 'with a user deactivated by the integration' do
        before { create(:nchat_profile, user: create(:customer, email:, active: false), deactivated_at: 1.day.ago) }

        include_examples 'ignoring the event', 'The organization is inactive.'
      end
    end

    context 'when the removal of the account already arrived' do
      before { create(:nchat_event, :account, kind: 'account_deleted') }

      include_examples 'ignoring the event', 'The account was deleted before.'
    end

    context 'when two have this account ID' do
      before { create_list(:organization, 2, idcaixa: '122') }

      it 'fails without changing anything' do
        expect { outcome }.to raise_error(Nchat::UnresolvableError).and(not_change { records })
      end
    end
  end

  describe 'new person' do
    it 'is created as a customer of the organization', :aggregate_failures do
      expect { outcome }.to change(User, :count).by(1)
      expect(person).to have_attributes(
        email:, login: email, firstname: 'Maria', lastname: 'da Silva', active: true, password: nil,
        organization_id: account_organization.id, organization_ids: [], role_ids: Role.signup_role_ids,
      )
      expect(person.nchat_profile).to have_attributes(created_by_integration: true, deactivated_at: nil)
      expect(membership(account_organization)).to have_attributes(state: 'active', ended_at: nil)
      expect(event.user).to eq(person)
    end

    it 'is created only once', :aggregate_failures do
      described_class.execute(event:)

      expect(person).to be_present
      expect { outcome }.not_to change { records }
      expect(outcome).to eq(Nchat::Outcome.applied)
    end

    it 'leaves the event to be saved by the caller', :aggregate_failures do
      outcome

      expect(event).to have_changes_to_save
      expect(event.reload).to have_attributes(status: 'pending', user_id: nil)
    end

    it 'gets no email', :aggregate_failures, performs_jobs: true do
      allow(NotificationFactory::Mailer).to receive(:deliver)

      perform_enqueued_jobs(commit_transaction: true) { outcome }

      expect(person).to be_present
      expect(NotificationFactory::Mailer).not_to have_received(:deliver)
    end

    it 'can log in after setting a password with the lost password link', :aggregate_failures do
      outcome

      token = User.password_reset_new_token(email)[:token].token
      Service::User::PasswordReset::Update.execute(token:, password: 'SOme-pass1')

      expect(Auth.new(email, 'SOme-pass1').valid!).to be(true)
      expect(person.last_login).to be_present
    end

    context 'with an empty name' do
      let(:person_name) { '' }

      it 'is identified by the email address', :aggregate_failures do
        outcome

        expect(person).to have_attributes(firstname: '', lastname: '')
        expect(person.fullname).to eq(email)
      end
    end

    context 'without a name' do
      let(:person_name) { nil }

      it 'is identified by the email address' do
        outcome

        expect(person.fullname).to eq(email)
      end
    end

    ['', '  ', nil].each do |blank_name|
      context "with the name #{blank_name.inspect} and an email address made of first and last name" do
        let(:email)       { 'maria.silva@example.com' }
        let(:person_name) { blank_name }

        it 'is named after the email address' do
          outcome

          expect(person).to have_attributes(firstname: 'Maria', lastname: 'Silva')
        end
      end
    end

    context 'with a single word as name' do
      let(:person_name) { 'Maria' }

      it 'has only a first name' do
        outcome

        expect(person).to have_attributes(firstname: 'Maria', lastname: '')
      end
    end

    context 'with a name of 300 characters' do
      # Longer than the column of the event, so it is not saved.
      let(:event) { build(:nchat_event, email:, person_name: "#{'M' * 120} #{'s' * 99} #{'t' * 79}") }

      it 'cuts each part to 100 characters, without a space at the end' do
        outcome

        expect(person).to have_attributes(firstname: 'M' * 100, lastname: 's' * 99)
      end
    end

    context 'with another organization assigned to the email domain' do
      let!(:domain_organization) { create(:organization, domain: 'example.com', domain_assignment: true) }

      it 'gets only the organization of the account' do
        outcome

        expect(person.all_organization_ids).to eq([account_organization.id])
      end

      it 'is deactivated after leaving that account', :aggregate_failures do
        outcome

        removal = create(:nchat_event, kind: 'account_user_deleted', email:)

        expect(Service::Nchat::PersonRemoved.execute(event: removal)).to eq(Nchat::Outcome.applied)
        expect(person).to have_attributes(active: false, organization_id: account_organization.id)
        expect(domain_organization.reload.members).to be_empty
      end
    end

    %w[ticket.agent chat.agent admin.user].each do |permission_name|
      context "when the signup role gives #{permission_name}" do
        before do
          role = create(:role, permission_names: permission_name)
          allow(Role).to receive(:signup_role_ids).and_return([*Role.signup_role_ids, role.id])
        end

        it 'fails without creating the user', :aggregate_failures do
          expect { outcome }
            .to raise_error(Nchat::UnresolvableError, 'The default signup role gives agent or admin permissions.')
            .and not_change(User, :count)
          expect(person).to be_nil
        end
      end
    end
  end

  describe 'existing person' do
    let!(:organization) { create(:organization, idcaixa: '122') }

    it 'joins without being marked as created by the integration', :aggregate_failures do
      user = create(:customer, email:, firstname: 'Mary', lastname: 'Old')

      expect { outcome }.not_to change(User, :count)
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(user.reload).to have_attributes(firstname: 'Mary', lastname: 'Old', organization_id: organization.id, organization_ids: [])
      expect(user.nchat_profile).to be_nil
      expect(membership(organization)).to have_attributes(state: 'active')
      expect(event.user).to eq(user)
    end

    it 'keeps the primary organization and gets the one of the account as a secondary one' do
      other = create(:organization)
      user  = create(:customer, email:, organization: other)
      outcome

      expect(user.reload).to have_attributes(organization_id: other.id, organization_ids: [organization.id])
    end

    it 'loses the organizations which were ended', :aggregate_failures do
      ended = create(:organization)
      user  = create(:customer, email:, organization: ended)
      Nchat::Affiliation.new(user).finish!(ended)
      outcome

      expect(user.reload).to have_attributes(organization_id: organization.id, organization_ids: [])
      expect(membership(ended).state).to eq('left')
    end

    it 'fails without changing anything if two users have the email address' do
      Setting.set('user_email_multiple_use', true)
      create_list(:customer, 2, email:)

      expect { outcome }.to raise_error(Nchat::UnresolvableError).and(not_change { records })
    end
  end

  describe 'protected person' do
    shared_examples 'ignoring a protected person' do
      include_examples 'ignoring the event', 'Protected person (internal email, agent or admin).'
    end

    context 'with an internal email address' do
      let(:email) { 'ana@newbyte.net.br' }

      include_examples 'ignoring a protected person'

      context 'when a customer already has it' do
        before { create(:customer, email:) }

        include_examples 'ignoring a protected person'
      end
    end

    context 'with an agent' do
      let!(:agent) { create(:agent, email:) }

      include_examples 'ignoring a protected person'

      it 'tells which user was examined' do
        outcome

        expect(event.user).to eq(agent)
      end
    end

    context 'with a user who has only an admin permission' do
      before { create(:user, email:, roles: [create(:role, permission_names: 'admin.user')]) }

      include_examples 'ignoring a protected person'
    end

    context 'with an agent deactivated by the integration' do
      before { create(:nchat_profile, user: create(:agent, email:, active: false), deactivated_at: 1.day.ago) }

      include_examples 'ignoring a protected person'
    end
  end

  describe 'inactive person' do
    shared_examples 'ignoring a person deactivated by somebody else' do
      include_examples 'ignoring the event', 'The user was deactivated outside of this integration.'
    end

    context 'when somebody else deactivated a user without a profile' do
      before { create(:customer, email:, active: false) }

      include_examples 'ignoring a person deactivated by somebody else'
    end

    context 'when somebody else deactivated a user created by the integration' do
      before do
        described_class.execute(event: create(:nchat_event, email:, account_id: 134))
        person.update!(active: false)
      end

      include_examples 'ignoring a person deactivated by somebody else'
    end

    context 'when somebody else activated and deactivated the user after the integration did' do
      before do
        create(:nchat_profile, user: create(:customer, email:, active: false), deactivated_at: 1.day.ago)
        person.update!(active: true)
        person.update!(active: false)
      end

      include_examples 'ignoring a person deactivated by somebody else'
    end

    context 'when the integration deactivated the user' do
      let!(:organization)     { create(:organization, idcaixa: '122') }
      let!(:old_organization) { create(:organization, idcaixa: '134') }
      let!(:user)             { create(:customer, email:, organization: old_organization) }
      let!(:ticket)           { create(:ticket, customer: user, organization: old_organization) }

      before do
        Setting.set('ticket_organization_reassignment', true)
        create(:nchat_profile, user:, created_by_integration: true)

        Service::Nchat::PersonRemoved.execute(event: create(:nchat_event, kind: 'account_user_deleted', email:, account_id: 134))
      end

      it 'activates the same user in the organization of the event', :aggregate_failures do
        expect(user.reload.active).to be(false)
        expect { outcome }.not_to change(User, :count)
        expect(outcome).to eq(Nchat::Outcome.applied)
        expect(user.reload).to have_attributes(active: true, organization_id: organization.id, organization_ids: [])
        expect(user.nchat_profile.reload).to have_attributes(created_by_integration: true, deactivated_at: nil)
      end

      it 'keeps the old tickets in the old organization', :aggregate_failures do
        outcome

        expect(user.reload.all_organization_ids).to eq([organization.id])
        expect(ticket.reload.organization_id).to eq(old_organization.id)

        ticket.update!(title: 'Changed')

        expect(ticket.reload.organization_id).to eq(old_organization.id)
      end

      it 'activates the user in the same organization', :aggregate_failures do
        event.update!(account_id: 134)
        outcome

        expect(user.reload).to have_attributes(active: true, organization_id: old_organization.id, organization_ids: [])
        expect(membership(old_organization)).to have_attributes(state: 'active', ended_at: nil)
      end

      it 'leaves a later deactivation by somebody else to them' do
        outcome
        User.find(user.id).update!(active: false)

        expect(described_class.execute(event:)).to eq(Nchat::Outcome.ignored('The user was deactivated outside of this integration.'))
      end
    end
  end
end
