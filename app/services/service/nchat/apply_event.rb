# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Applies the rule of a pending event and stores the result with the changes, all or nothing.
class Service::Nchat::ApplyEvent < Service::Base
  RULES = {
    'account_created'      => Service::Nchat::AccountCreated,
    'account_deleted'      => Service::Nchat::AccountDeleted,
    'account_user_created' => Service::Nchat::PersonAdded,
    'account_user_deleted' => Service::Nchat::PersonRemoved,
  }.freeze

  attr_reader :event

  def initialize(event:)
    @event = event
  end

  def execute
    # Otherwise the history would name whoever changed the record last.
    UserInfo.with_user_id(1) do
      announce_after_commit do
        Nchat::Lock.synchronize do
          # Before the lock was free, another job may have applied it, or somebody turned the integration off.
          event.reload
          apply! if event.status == 'pending' && Nchat.enabled?
        end
      end
    end
  end

  private

  # Transaction.execute would also dispatch before a rollback, and its queries there hide an error of the database.
  def announce_after_commit
    PushMessages.init
    yield
    TransactionDispatcher.commit
    PushMessages.finish
  ensure
    # Only an error leaves something here, which the next job of this thread would announce.
    TransactionDispatcher.reset
    PushMessages.flush
  end

  def apply!
    outcome = resolve
    event.update!(status: outcome.status, reason: outcome.reason)

    close_other_reviews! if event.person? && %w[applied review].include?(outcome.status)
  end

  def resolve
    return Nchat::Outcome.ignored(__('A newer event for the same person or account was already processed.')) if event.superseded?

    RULES.fetch(event.kind).execute(event:)
  end

  def close_other_reviews!
    Nchat::Event.where(status: 'review', user_id: event.user_id).where.not(id: event.id).find_each do |review|
      review.update!(status: 'ignored', reason: __('A newer event for this person was applied.'))
    end
  end
end
