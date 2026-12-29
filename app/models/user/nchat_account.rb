# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Ties the user to what the NChat integration knows about them.
module User::NchatAccount
  extend ActiveSupport::Concern

  included do
    has_one :nchat_profile, class_name: 'Nchat::Profile', inverse_of: :user, dependent: :destroy
    has_many :nchat_memberships, class_name: 'Nchat::Membership', inverse_of: :user, dependent: :destroy
    has_many :nchat_events, class_name: 'Nchat::Event', inverse_of: :user, dependent: :destroy
    has_many :nchat_decisions, class_name: 'Nchat::Event', foreign_key: :decided_by_id, inverse_of: :decided_by, dependent: :nullify

    association_attributes_ignored :nchat_profile, :nchat_memberships, :nchat_events, :nchat_decisions

    # Set by the integration on the saves it makes itself.
    attr_accessor :nchat_sync

    after_update :nchat_release_deactivation, if: -> { saved_change_to_active? && !nchat_sync }
  end

  # Like #nchat_reactivate!, only for a user whose row was locked before the decision.
  def nchat_deactivate!
    nchat_change_active!(false, deactivated_at: Time.current) if active?
  end

  def nchat_reactivate!
    nchat_change_active!(true, deactivated_at: nil)
  end

  def nchat_deactivated?
    !active? && nchat_profile&.deactivated_at.present?
  end

  private

  # Before anything is moved, as the unique indexes would stop the merge halfway.
  def nchat_prepare_merge!(duplicate_id)
    nchat_ensure_mergeable!(duplicate_id)

    # It tells how the duplicate was created and who deactivated it, which says nothing about this user.
    Nchat::Profile.where(user_id: duplicate_id).destroy_all
  end

  def nchat_ensure_mergeable!(duplicate_id)
    user_ids    = [id, duplicate_id]
    profiles    = Nchat::Profile.where(user_id: user_ids)
    memberships = Nchat::Membership.where(user_id: user_ids).group(:organization_id).having('COUNT(*) > 1')
    return if !profiles.many? && !memberships.exists?

    raise Exceptions::UnprocessableContent, __('These users cannot be merged, because both have an NChat profile or an NChat membership in the same organization.')
  end

  def nchat_change_active!(active, deactivated_at:)
    transaction do
      (nchat_profile || build_nchat_profile).update!(deactivated_at:)

      self.nchat_sync = true
      update!(active:)
    end
  ensure
    self.nchat_sync = false
  end

  # Once somebody else changes active, the deactivation is no longer the integration's to undo.
  def nchat_release_deactivation
    # Another object may have written the mark since the profile was loaded.
    reload_nchat_profile&.update!(deactivated_at: nil)
  end
end
