# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Nchat::Lookup do
  describe '.organization' do
    let!(:organization) { create(:organization, idcaixa: '122') }

    it 'finds the organization with exactly this account ID' do
      create(:organization, idcaixa: '1220')

      expect(described_class.organization(122)).to eq(organization)
    end

    it 'finds nothing for an unknown account ID' do
      expect(described_class.organization(12)).to be_nil
    end

    it 'finds nothing without an account ID' do
      create(:organization, idcaixa: '')

      expect([described_class.organization(nil), described_class.organization('')]).to eq([nil, nil])
    end

    it 'refuses to choose between two organizations' do
      create(:organization, idcaixa: '122')

      expect { described_class.organization(122) }
        .to raise_error(Nchat::UnresolvableError, 'More than one organization has this account ID.')
    end
  end

  describe '.user' do
    let!(:user) { create(:customer, email: 'person@example.com') }

    it 'finds the user with exactly this email address' do
      expect(described_class.user('person@example.com')).to eq(user)
    end

    it 'does not search for parts or patterns of an email address', :aggregate_failures do
      expect(described_class.user('person')).to be_nil
      expect(described_class.user('%@example.com')).to be_nil
      expect(described_class.user(user.firstname)).to be_nil
    end

    it 'finds nothing for an empty email address, even with users without one', :aggregate_failures do
      create_list(:customer, 2, email: '')

      expect(described_class.user('')).to be_nil
      expect(described_class.user(nil)).to be_nil
    end

    it 'refuses to choose between two users' do
      Setting.set('user_email_multiple_use', true)
      create(:customer, email: 'person@example.com')

      expect { described_class.user('person@example.com') }
        .to raise_error(Nchat::UnresolvableError, 'More than one user has this email address.')
    end
  end
end
