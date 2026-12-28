# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe AddNchatIntegration, :aggregate_failures, type: :db_migration do
  let(:names) { %w[nchat_integration nchat_token] }

  def definition(name)
    Setting.find_by!(name: name).slice(:title, :area, :description, :options, :preferences, :frontend)
  end

  def remove_settings
    Setting.where(name: names).destroy_all
  end

  context 'without the settings' do
    before do
      remove_settings
      migrate
    end

    it 'creates the switch turned off and a random token' do
      expect(Setting.get('nchat_integration')).to be(false)
      expect(Setting.get('nchat_token').length).to eq(64)
    end
  end

  context 'with the settings already stored' do
    let(:token) { SecureRandom.hex(32) }

    before do
      Setting.set('nchat_integration', true)
      Setting.set('nchat_token', token)
      migrate
    end

    it 'keeps their values' do
      expect(Setting.get('nchat_integration')).to be(true)
      # Compared as a boolean so that a failure never prints a token.
      expect(Setting.get('nchat_token') == token).to be(true)
    end
  end

  # The suite's database reset runs db:seed, so the settings found here are the seeded ones.
  it 'defines the settings exactly as the seeds do' do
    seeded       = names.map { |name| definition(name) }
    seeded_state = Setting.find_by!(name: 'nchat_integration').state_initial

    remove_settings
    migrate

    expect(names.map { |name| definition(name) }).to eq(seeded)
    expect(Setting.find_by!(name: 'nchat_integration').state_initial).to eq(seeded_state)
  end
end
