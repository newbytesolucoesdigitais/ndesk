# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe AddNchatIntegration, :aggregate_failures, type: :db_migration do
  let(:names)            { %w[nchat_integration nchat_token] }
  let(:scheduler_method) { 'NchatEventsMaintenanceJob.perform_now' }

  def definition(name)
    Setting.find_by!(name: name).slice(:title, :area, :description, :options, :preferences, :frontend)
  end

  def scheduler_definition
    Scheduler.find_by!(method: scheduler_method).slice(:name, :period, :prio, :active, :timeplan)
  end

  def remove_records
    Setting.where(name: names).destroy_all
    Scheduler.where(method: scheduler_method).destroy_all
  end

  context 'without the settings and the scheduler' do
    before do
      remove_records
      migrate
    end

    it 'creates the switch turned off and a random token' do
      expect(Setting.get('nchat_integration')).to be(false)
      expect(Setting.get('nchat_token').length).to eq(64)
    end

    it 'creates the maintenance, every 10 minutes' do
      expect(Scheduler.find_by(method: scheduler_method)).to have_attributes(period: 600, active: true)
    end
  end

  context 'with a new setup', system_init_done: false do
    before do
      remove_records
      migrate
    end

    it 'leaves everything to the seeds' do
      expect(Setting.where(name: names)).to be_empty
      expect(Scheduler.where(method: scheduler_method)).to be_empty
    end
  end

  context 'with the settings and the scheduler already stored' do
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

    it 'does not add a second scheduler' do
      expect(Scheduler.where(method: scheduler_method).count).to eq(1)
    end
  end

  # The suite's database reset runs db:seed, so the records found here are the seeded ones.
  it 'defines the settings and the scheduler exactly as the seeds do' do
    seeded           = names.map { |name| definition(name) }
    seeded_state     = Setting.find_by!(name: 'nchat_integration').state_initial
    seeded_scheduler = scheduler_definition

    remove_records
    migrate

    expect(names.map { |name| definition(name) }).to eq(seeded)
    expect(Setting.find_by!(name: 'nchat_integration').state_initial).to eq(seeded_state)
    expect(scheduler_definition).to eq(seeded_scheduler)
  end
end
