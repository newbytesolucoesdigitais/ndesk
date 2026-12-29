# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Nchat::Membership < ApplicationModel
  # ended: left the account, the organization stays on the user.
  # left:  left the account and the organization was removed from the user.
  STATES = %w[active ended left].freeze

  belongs_to :user
  belongs_to :organization

  validates :state, inclusion: { in: STATES }

  def self.left?(user_id:, organization_id:)
    exists?(user_id:, organization_id:, state: 'left')
  end
end
