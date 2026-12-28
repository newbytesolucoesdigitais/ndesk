# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe 'NChat seeds', :aggregate_failures do # rubocop:disable RSpec/DescribeClass
  it 'seeds the integration turned off' do
    expect(Setting.get('nchat_integration')).to be(false)
  end

  it 'seeds a random token' do
    expect(Setting.get('nchat_token').to_s.length).to eq(64)
  end

  it 'keeps both settings away from the frontend and limited to integration admins' do
    %w[nchat_integration nchat_token].each do |name|
      setting = Setting.find_by(name: name)

      expect(setting).to have_attributes(frontend: false)
      expect(setting.preferences[:permission]).to eq(['admin.integration'])
    end
  end

  it 'treats the token as sensitive' do
    expect(Setting.find_by(name: 'nchat_token')).to be_sensitive
  end

  it 'seeds the maintenance of the events, every 10 minutes' do
    expect(Scheduler.where(method: 'NchatEventsMaintenanceJob.perform_now'))
      .to contain_exactly(have_attributes(name: 'Process and clean up NChat events.', period: 600, prio: 2, active: true))
  end

  it 'has the organization column the integration matches on' do
    expect(Organization.column_names).to include('idcaixa')
  end
end
