# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Nchat::Protection do
  describe '.protected?' do
    def protected?(email: 'person@example.com', user: nil)
      described_class.protected?(email:, user:)
    end

    def user_with(*permission_names)
      create(:user, roles: [create(:role, permission_names:)])
    end

    it 'is true for an internal email address', :aggregate_failures do
      expect(protected?(email: 'ana@newbyte.net.br')).to be(true)
      expect(protected?(email: 'Ana@NewByte.net.br')).to be(true)
      expect(protected?(email: 'ana@newbyte.net.br', user: create(:customer))).to be(true)
    end

    it 'is false for an email address which only looks like an internal one', :aggregate_failures do
      expect(protected?(email: 'ana@fakenewbyte.net.br')).to be(false)
      expect(protected?(email: 'ana@newbyte.net.br.exemplo.com')).to be(false)
      expect(protected?(email: 'newbyte.net.br@example.com')).to be(false)
      expect(protected?(email: nil)).to be(false)
    end

    it 'is true for an agent and for an admin', :aggregate_failures do
      expect(protected?(user: create(:agent))).to be(true)
      expect(protected?(user: create(:admin_only))).to be(true)
      expect(protected?(user: create(:agent_and_customer))).to be(true)
    end

    %w[ticket.agent chat.agent cti.agent admin.user admin.integration].each do |permission_name|
      it "is true for a user with only #{permission_name}" do
        expect(protected?(user: user_with(permission_name))).to be(true)
      end
    end

    it 'is true for an inactive agent' do
      expect(protected?(user: create(:agent, active: false))).to be(true)
    end

    it 'is false for a customer' do
      expect(protected?(user: create(:customer))).to be(false)
    end

    it 'is false for a user with other permissions only' do
      expect(protected?(user: user_with('ticket.customer', 'knowledge_base.reader', 'report'))).to be(false)
    end
  end

  describe '.privileged?' do
    it 'takes a role too', :aggregate_failures do
      expect(described_class.privileged?(create(:role, :agent))).to be(true)
      expect(described_class.privileged?(create(:role, permission_names: 'admin.user'))).to be(true)
      expect(described_class.privileged?(create(:role, :customer))).to be(false)
    end
  end
end
