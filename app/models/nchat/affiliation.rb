# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Follows the accounts of a person in the organizations of their user, without moving any ticket.
class Nchat::Affiliation
  attr_reader :user

  def initialize(user)
    @user = user
  end

  # An organization which was left counts again once somebody adds it back to the user.
  def current_organization_ids
    user.all_organization_ids - memberships.where(state: 'ended').pluck(:organization_id)
  end

  # The accounts the person is in, oldest first. Somebody may have taken their organization from the user by hand.
  def active_organization_ids
    memberships.where(state: 'active').reorder(:started_at, :id).pluck(:organization_id)
  end

  def join!(organization)
    User.transaction do
      # Read before the membership starts, which would put this organization ahead of the others.
      kept_ids = by_precedence(current_organization_ids)
      # Whoever is back in their primary organization keeps it.
      kept_ids.unshift(organization.id) if user.organization_id == organization.id

      activate!(organization)
      memberships.where(state: 'ended').find_each { it.update!(state: 'left') }

      # Goes last, to become the primary organization only if there is no other.
      arrange!(kept_ids | [organization.id])
    end
  end

  def leave!(organization)
    User.transaction do
      close!(organization, 'left')
      arrange!(by_precedence(user.all_organization_ids - [organization.id]))
    end
  end

  def finish!(organization)
    User.transaction do
      close!(organization, user.organization_id?(organization.id) ? 'ended' : 'left')
    end
  end

  private

  def memberships
    Nchat::Membership.where(user_id: user.id)
  end

  def activate!(organization)
    membership = memberships.find_or_initialize_by(organization_id: organization.id)
    return if membership.persisted? && membership.state == 'active'

    membership.update!(state: 'active', started_at: Time.current, ended_at: nil)
  end

  def close!(organization, state)
    membership = memberships.find_or_initialize_by(organization_id: organization.id)

    # Whoever was there before the integration has no known start.
    membership.started_at ||= Time.current
    membership.update!(state:, ended_at: Time.current)
  end

  # The primary organization stays. Without it, the oldest active membership comes first, then the lowest ID,
  # and an ended one only if nothing else is left.
  def by_precedence(ids)
    [user.organization_id, *active_organization_ids, *current_organization_ids.sort, *ids.sort] & ids
  end

  # The secondary organizations are written at once, and the save refuses a primary one which is still among them.
  def arrange!(ids)
    previous = user.skip_ticket_organization_update

    # A save without changes would hide those of an earlier one in the same transaction from the search index.
    return if ids.sort == user.all_organization_ids.sort

    primary_id, *secondary_ids = ids

    user.skip_ticket_organization_update = true
    user.organization_ids = secondary_ids
    user.organization_id  = primary_id
    # The secondary organizations are no column of the user, so alone they would not count as a change.
    user.updated_at = Time.current
    user.save!
  ensure
    user.skip_ticket_organization_update = previous
  end
end
