# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class NchatEventsMaintenanceJob < ApplicationJob
  def perform
    Nchat::Event.expired.delete_all
    return if !Setting.get('nchat_integration')

    Nchat::Event.stalled.find_each { NchatEventJob.perform_later(it.id) }
  end
end
