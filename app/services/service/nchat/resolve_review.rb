# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# The decision about an event to be reviewed. It may be open for weeks, so everything is checked again.
class Service::Nchat::ResolveReview < Service::Base
  DECISIONS = %w[deactivate keep].freeze

  requires_current_user!

  attr_reader :event, :decision

  def initialize(event:, decision:)
    @event    = event
    @decision = decision
  end

  def execute
    raise Exceptions::UnprocessableContent, __('Unknown decision.') if DECISIONS.exclude?(decision)

    Nchat::Lock.synchronize do
      event.reload
      raise Exceptions::UnprocessableContent, __('Only events to be reviewed can be decided.') if event.status != 'review'

      outcome = decision == 'deactivate' ? deactivate : keep
      event.update!(status: outcome.status, reason: outcome.reason, decided_by: current_user, decided_at: Time.current)
    end
  end

  private

  def keep
    return Nchat::Outcome.ignored(__('The user is already inactive.')) if !event.user.active?

    Nchat::Outcome.ignored(__('Kept active by decision.'))
  end

  # Only the user who was examined: the email address may belong to somebody else by now.
  def deactivate
    # Locked before the checks, so that nobody changes what was checked.
    user = event.user.lock!

    return Nchat::Outcome.ignored(__('The email address of this user has changed.')) if user.email != event.email
    return Nchat::Outcome.ignored(Nchat::Protection::REASON) if Nchat::Protection.protected?(email: event.email, user:)
    return Nchat::Outcome.ignored(__('The user is already inactive.')) if !user.active?
    return Nchat::Outcome.ignored(__('The person belongs to another organization now.')) if Nchat::Affiliation.new(user).current_organization_ids.any?

    user.nchat_deactivate!

    Nchat::Outcome.applied
  end
end
