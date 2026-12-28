# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# The people of the account are handled by their own removal events.
class Service::Nchat::AccountDeleted < Service::Base
  attr_reader :event

  def initialize(event:)
    @event = event
  end

  def execute
    organization = Nchat::Lookup.organization(event.account_id)
    return Nchat::Outcome.ignored(__('No organization with this account ID exists.')) if !organization

    organization.update!(active: false)

    Nchat::Outcome.applied
  end
end
