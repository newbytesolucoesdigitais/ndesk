# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

module Nchat
  def self.table_name_prefix
    'nchat_'
  end

  # Not Setting.get: its cache would keep the integration running for some seconds after it was turned off.
  def self.enabled?
    Setting.find_by(name: 'nchat_integration')&.state_current&.dig('value').present?
  end
end
