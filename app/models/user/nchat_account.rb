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

  # Reads the locked row, as somebody else may have deactivated the user in the meantime.
  def nchat_deactivate!
    with_lock do
      nchat_change_active!(false, deactivated_at: Time.current) if active?
    end
  end

  def nchat_reactivate!
    nchat_change_active!(true, deactivated_at: nil)
  end

  def nchat_deactivated?
    !active? && nchat_profile&.deactivated_at.present?
  end

  private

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
