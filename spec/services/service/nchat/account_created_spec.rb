# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::AccountCreated do
  subject(:outcome) { described_class.execute(event:) }

  let(:account_name) { 'Pousada Sol' }
  let(:event)        { create(:nchat_event, :account, account_name:) }

  def created_organization
    Nchat::Lookup.organization(122)
  end

  context 'without an organization of this account' do
    it 'creates it with the name and the ID of the account', :aggregate_failures do
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(created_organization).to have_attributes(name: 'Pousada Sol', idcaixa: '122', active: true)
    end

    it 'takes the account from an event of a person', :aggregate_failures do
      person_event = create(:nchat_event, kind: 'account_user_created', account_name:)

      expect(described_class.execute(event: person_event)).to eq(Nchat::Outcome.applied)
      expect(created_organization).to have_attributes(name: 'Pousada Sol', idcaixa: '122')
    end

    context 'when the name is already used in another case' do
      before { create(:organization, name: 'pousada sol') }

      it 'appends the account ID' do
        outcome

        expect(created_organization.name).to eq('Pousada Sol (122)')
      end

      it 'falls back to the account ID if that name is used too' do
        create(:organization, name: 'POUSADA SOL (122)')
        outcome

        expect(created_organization.name).to eq('Conta NChat 122')
      end
    end

    context 'with a name of 200 characters' do
      let(:account_name) { 'a' * 200 }

      it 'cuts it to 150 characters' do
        outcome

        expect(created_organization.name).to eq('a' * 150)
      end

      it 'keeps 150 characters with the account ID appended' do
        create(:organization, name: 'a' * 150)
        outcome

        expect(created_organization.name).to eq("#{'a' * 144} (122)")
      end
    end

    context 'with a name which has a space where it is cut' do
      let(:account_name) { "#{'a' * 143} #{'b' * 5} #{'c' * 50}" }

      it 'leaves no space at the end' do
        outcome

        expect(created_organization.name).to eq("#{'a' * 143} #{'b' * 5}")
      end

      it 'leaves a single space before the account ID' do
        create(:organization, name: "#{'a' * 143} #{'b' * 5}")
        outcome

        expect(created_organization.name).to eq("#{'a' * 143} (122)")
      end
    end

    ['', '   ', nil].each do |empty_name|
      context "with the account name #{empty_name.inspect}" do
        let(:account_name) { empty_name }

        it 'uses the account ID' do
          outcome

          expect(created_organization.name).to eq('Conta NChat 122')
        end
      end
    end
  end

  context 'when the column holds fewer digits than the account ID has' do
    include_context 'with a limited idcaixa column', 2

    it 'fails instead of using the ID of another account' do
      expect { outcome }.to raise_error(Nchat::UnresolvableError, 'The organization field idcaixa cannot hold this account ID.')
    end
  end

  context 'when the column holds just as many digits as the account ID has' do
    include_context 'with a limited idcaixa column', 3

    it 'creates the organization', :aggregate_failures do
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(created_organization).to have_attributes(name: 'Pousada Sol', idcaixa: '122')
    end
  end

  context 'with an active organization of this account' do
    let!(:organization) { create(:organization, name: 'Old Name', idcaixa: '122') }

    it 'changes nothing, not even the name', :aggregate_failures do
      expect { outcome }.not_to change { [Organization.count, organization.reload.attributes] }
      expect(outcome).to eq(Nchat::Outcome.applied)
    end
  end

  context 'with an inactive organization of this account' do
    let!(:organization) { create(:organization, idcaixa: '122', active: false) }

    it 'ignores the event', :aggregate_failures do
      expect { outcome }.not_to change { [Organization.count, organization.reload.attributes] }
      expect(outcome).to eq(Nchat::Outcome.ignored('The organization is inactive.'))
    end
  end

  context 'with two organizations of this account' do
    before { create_list(:organization, 2, idcaixa: '122') }

    it 'fails without creating another one', :aggregate_failures do
      expect { outcome }.to raise_error(Nchat::UnresolvableError)
      expect(Organization.where(idcaixa: '122').count).to eq(2)
    end
  end

  describe 'removal of the account' do
    def removal(**attributes)
      create(:nchat_event, :account, kind: 'account_deleted', **attributes)
    end

    %w[pending applied ignored review failed].each do |status|
      it "ignores the event if the removal arrived before and is #{status}", :aggregate_failures do
        removal(status:)

        expect { outcome }.not_to change(Organization, :count)
        expect(outcome).to eq(Nchat::Outcome.ignored('The account was deleted before.'))
      end
    end

    it 'ignores the event if the removal arrived after it', :aggregate_failures do
      event
      removal

      expect { outcome }.not_to change(Organization, :count)
      expect(outcome).to eq(Nchat::Outcome.ignored('The account was deleted before.'))
    end

    it 'does not count a rejected removal' do
      removal(status: 'rejected')

      expect(outcome).to eq(Nchat::Outcome.applied)
    end

    it 'does not count the removal of another account' do
      removal(account_id: 123)

      expect(outcome).to eq(Nchat::Outcome.applied)
    end
  end
end
