# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Service::Nchat::PersonRemoved < Service::Base
  attr_reader :event

  def initialize(event:)
    @event = event
  end

  def execute
    event.user = Nchat::Lookup.user(event.email)

    return Nchat::Outcome.ignored(__('Protected person (internal email, agent or admin).')) if Nchat::Protection.protected?(email: event.email, user: event.user)
    return Nchat::Outcome.ignored(__('No user with this email address exists.')) if !event.user

    organization = Nchat::Lookup.organization(event.account_id)
    return Nchat::Outcome.ignored(__('No organization with this account ID exists.')) if !organization

    remove_from(organization)
  end

  private

  def remove_from(organization)
    affiliation = Nchat::Affiliation.new(event.user)
    current_ids = affiliation.current_organization_ids
    return Nchat::Outcome.ignored(__('The person does not belong to this organization.')) if current_ids.exclude?(organization.id)

    if event.user.active? && current_ids.many?
      affiliation.leave!(organization)
      return Nchat::Outcome.applied
    end

    affiliation.finish!(organization)
    return Nchat::Outcome.applied if !event.user.active?
    return Nchat::Outcome.review(__('The person existed before this integration and may belong to another account.')) if !event.user.nchat_profile&.created_by_integration?

    event.user.nchat_deactivate!

    Nchat::Outcome.applied
  end
end
