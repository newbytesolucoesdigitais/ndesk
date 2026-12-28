# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Controllers::Integration::NchatEventsControllerPolicy < Controllers::ApplicationControllerPolicy
  default_permit!('admin.integration.nchat')
end
