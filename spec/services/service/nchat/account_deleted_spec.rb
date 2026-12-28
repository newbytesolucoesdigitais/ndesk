# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::AccountDeleted do
  subject(:outcome) { described_class.execute(event:) }

  let(:event) { create(:nchat_event, :account, kind: 'account_deleted') }

  context 'with the organization of this account' do
    let!(:organization) { create(:organization, name: 'Pousada Sol', idcaixa: '122') }
    let!(:member)       { create(:customer, organization:) }

    it 'deactivates the organization', :aggregate_failures do
      expect(outcome).to eq(Nchat::Outcome.applied)
      expect(organization.reload).to have_attributes(active: false, name: 'Pousada Sol', idcaixa: '122')
    end

    it 'leaves its members as they are' do
      expect { outcome }.not_to change { member.reload.attributes }
    end

    it 'applies a repeated removal without changes', :aggregate_failures do
      described_class.execute(event:)

      expect { outcome }.not_to change { organization.reload.attributes }
      expect(outcome).to eq(Nchat::Outcome.applied)
    end
  end

  context 'without an organization of this account' do
    before { create(:organization, idcaixa: '123') }

    it 'ignores the event', :aggregate_failures do
      expect { outcome }.not_to change { Organization.pluck(:id, :active) }
      expect(outcome).to eq(Nchat::Outcome.ignored('No organization with this account ID exists.'))
    end
  end

  context 'with two organizations of this account' do
    let!(:organizations) { create_list(:organization, 2, idcaixa: '122') }

    it 'fails without changing any', :aggregate_failures do
      expect { outcome }.to raise_error(Nchat::UnresolvableError)
      expect(organizations.map { it.reload.active }).to eq([true, true])
    end
  end
end
