# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Gives a failed event all of its attempts again. NchatEventJob applies it.
class Service::Nchat::RetryEvent < Service::Base
  attr_reader :event

  def initialize(event:)
    @event = event
  end

  def execute
    Nchat::Lock.synchronize do
      event.reload
      raise Exceptions::UnprocessableContent, __('Only failed events can be processed again.') if event.status != 'failed'

      event.update!(status: 'pending', attempts: 0, reason: nil)
    end

    enqueue
  end

  private

  def enqueue
    NchatEventJob.perform_later(event.id)
  rescue => e
    # NchatEventsMaintenanceJob enqueues it again.
    Rails.logger.error e
  end
end
