# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Whom the integration never creates or changes.
module Nchat::Protection
  EMAIL_DOMAIN = 'newbyte.net.br'.freeze
  PERMISSIONS  = %w[ticket.agent chat.agent cti.agent admin.*].freeze
  REASON       = __('Protected person (internal email, agent or admin).')

  def self.protected?(email:, user:)
    internal_email?(email) || (user.present? && privileged?(user))
  end

  # Takes a user or a role.
  def self.privileged?(object)
    Auth::Permissions.authorized?(object, PERMISSIONS)
  end

  def self.internal_email?(email)
    email.to_s.downcase.end_with?("@#{EMAIL_DOMAIN}")
  end
  private_class_method :internal_email?
end
