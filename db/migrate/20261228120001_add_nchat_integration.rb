# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class AddNchatIntegration < ActiveRecord::Migration[8.1]
  def change
    # return if it's a new setup (fresh installs get these via db/seeds)
    return if !Setting.exists?(name: 'system_init_done')

    Setting.create_if_not_exists(
      title:       'NChat integration',
      name:        'nchat_integration',
      area:        'Integration::Switch',
      description: 'Defines if the NChat integration is enabled or not.',
      options:     {
        form: [
          {
            display: '',
            null:    true,
            name:    'nchat_integration',
            tag:     'boolean',
            options: {
              true  => 'yes',
              false => 'no',
            },
          },
        ],
      },
      state:       false,
      preferences: {
        prio:       1,
        permission: ['admin.integration'],
      },
      frontend:    false
    )
    Setting.create_if_not_exists(
      title:       'NChat token',
      name:        'nchat_token',
      area:        'Core',
      description: 'Defines the token that authenticates the events sent by NChat.',
      options:     {},
      state:       SecureRandom.hex(32),
      preferences: {
        permission: ['admin.integration'],
      },
      frontend:    false
    )
    Scheduler.create_if_not_exists(
      name:          'Process and clean up NChat events.',
      method:        'NchatEventsMaintenanceJob.perform_now',
      period:        10.minutes,
      prio:          2,
      active:        true,
      last_run:      Time.zone.now,
      updated_by_id: 1,
      created_by_id: 1,
    )
  end
end
