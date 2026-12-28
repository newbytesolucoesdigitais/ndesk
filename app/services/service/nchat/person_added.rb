# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Service::Nchat::PersonAdded < Service::Base
  NAME_LIMIT = 100

  attr_reader :event

  def initialize(event:)
    @event = event
  end

  def execute
    event.user = Nchat::Lookup.user(event.email)

    return Nchat::Outcome.ignored(Nchat::Protection::REASON) if Nchat::Protection.protected?(email: event.email, user: event.user)
    return Nchat::Outcome.ignored(__('The user was deactivated outside of this integration.')) if deactivated_by_somebody_else?

    account_outcome = Service::Nchat::AccountCreated.execute(event:)
    return account_outcome if account_outcome.status != 'applied'

    join!(Nchat::Lookup.organization(event.account_id))

    Nchat::Outcome.applied
  end

  private

  def deactivated_by_somebody_else?
    event.user && !event.user.active? && !event.user.nchat_deactivated?
  end

  def join!(organization)
    event.user ||= create_user!(organization)
    event.user.nchat_reactivate! if !event.user.active?

    Nchat::Affiliation.new(event.user).join!(organization)
  end

  def create_user!(organization)
    firstname, lastname = name_parts

    user = User.create!(
      firstname:,
      lastname:,
      email:         event.email,
      # Without it, the organization assigned to the email domain would be taken.
      organization:,
      role_ids:      signup_role_ids,
      # There is no current user when an event is applied in the background.
      created_by_id: 1,
      updated_by_id: 1,
    )
    user.create_nchat_profile!(created_by_integration: true)

    user
  end

  def name_parts
    name = event.person_name.to_s
    # The user is then named after the email address.
    return ['', ''] if name.blank?

    # There is no guess for a single word.
    (User.name_guess(name) || [name, '']).map { it.first(NAME_LIMIT) }
  end

  def signup_role_ids
    role_ids = Role.signup_role_ids
    return role_ids if Role.where(id: role_ids).none? { Nchat::Protection.privileged?(it) }

    raise Nchat::UnresolvableError, __('The default signup role gives agent or admin permissions.')
  end
end
