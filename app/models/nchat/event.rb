# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Nchat::Event < ApplicationModel
  KINDS         = %w[account_created account_deleted account_user_created account_user_deleted].freeze
  PERSON_KINDS  = %w[account_user_created account_user_deleted].freeze
  STATUSES      = %w[pending applied ignored rejected review failed].freeze
  STALLED_AFTER = 10.minutes

  belongs_to :user, optional: true
  belongs_to :decided_by, class_name: 'User', optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :account_id, presence: true, unless: :rejected?
  validates :email, presence: true, if: -> { person? && !rejected? }

  scope :stalled, -> { where(status: 'pending', updated_at: ...STALLED_AFTER.ago) }
  scope :unresolved, -> { where(status: %w[failed review]).or(stalled) }
  scope :expired, -> { where(status: %w[applied ignored rejected], updated_at: ...90.days.ago) }

  def person?
    PERSON_KINDS.include?(kind)
  end

  def stalled?
    status == 'pending' && updated_at < STALLED_AFTER.ago
  end

  def rejected?
    status == 'rejected'
  end

  # An old event must not undo a newer one of the same person, or account, which was already resolved.
  def superseded?
    # The ID of an account is never reused, so its removal is final.
    return false if kind == 'account_deleted'

    self.class
      .where(kind: person? ? PERSON_KINDS : KINDS - PERSON_KINDS, account_id:, email:, status: superseding_statuses)
      .exists?(['id > ?', id])
  end

  private

  # An ignored event changed nothing, so it does not cancel a removal.
  def superseding_statuses
    return %w[applied review] if kind == 'account_user_deleted'

    %w[applied review ignored]
  end
end
