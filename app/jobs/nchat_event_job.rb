# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class NchatEventJob < ApplicationJob
  MAX_ATTEMPTS = 5

  # The attempts are counted in the event. With retry_on, a second job of the same event would bring its own.
  def perform(event_id)
    return if !Setting.get('nchat_integration')

    event = Nchat::Event.find_by(id: event_id)
    return if !event

    Service::Nchat::ApplyEvent.execute(event:)
  rescue => e
    Rails.logger.error e
    record_failure(event_id, e)
  end

  private

  def record_failure(event_id, error)
    Nchat::Lock.synchronize do
      # Not the event which was applied: it may hold a user undone by the rollback, and would save them again.
      event = Nchat::Event.find_by(id: event_id, status: 'pending')
      next if !event

      event.attempts += 1

      if event.attempts >= MAX_ATTEMPTS || error.is_a?(Nchat::UnresolvableError)
        event.update!(status: 'failed', reason: error.message)
      else
        event.save!
        self.class.set(wait: event.attempts * 30.seconds).perform_later(event.id)
      end
    end
  end
end
