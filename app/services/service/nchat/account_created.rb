# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Takes only the account ID and name of the event, so that an event of a person creates the organization too.
class Service::Nchat::AccountCreated < Service::Base
  NAME_LIMIT = 150

  attr_reader :event

  def initialize(event:)
    @event = event
  end

  def execute
    organization = Nchat::Lookup.organization(event.account_id)
    return outcome_for(organization) if organization
    return Nchat::Outcome.ignored(__('The account was deleted before.')) if deleted?

    create_organization!

    Nchat::Outcome.applied
  end

  private

  def outcome_for(organization)
    return Nchat::Outcome.applied if organization.active?

    Nchat::Outcome.ignored(__('The organization is inactive.'))
  end

  def deleted?
    Nchat::Event
      .where(kind: 'account_deleted', account_id: event.account_id)
      .where.not(status: 'rejected')
      .exists?
  end

  def create_organization!
    account_id   = event.account_id.to_s
    organization = Organization.create!(name: free_name, idcaixa: account_id, created_by_id: 1, updated_by_id: 1)

    # A text longer than its column is cut on save, and what is left may be the ID of another account.
    return if organization.idcaixa.to_s == account_id

    raise Nchat::UnresolvableError, __('The organization field idcaixa cannot hold this account ID.')
  end

  def free_name
    account_name = event.account_name.to_s.strip
    fallback     = "Conta NChat #{event.account_id}"
    return fallback if account_name.empty?

    suffix     = " (#{event.account_id})"
    candidates = [cut(account_name, NAME_LIMIT), "#{cut(account_name, NAME_LIMIT - suffix.length)}#{suffix}"]

    candidates.find { !name_taken?(it) } || fallback
  end

  def cut(name, limit)
    name.first(limit).rstrip
  end

  # Matches the case insensitive uniqueness of organization names.
  def name_taken?(name)
    Organization.exists?(['LOWER(name) = LOWER(?)', name])
  end
end
