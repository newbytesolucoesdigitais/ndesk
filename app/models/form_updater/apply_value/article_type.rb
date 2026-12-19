# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# NDesk: agents only reply by phone in the new apps, which hide the types below (see the note and email plugins of the
# frontend). A shared draft or a stored reply can still bring one of them, older than the rule or from the classic desktop
# app, and the channel field of the form accepts any value. They are replaced here, the one place both come through, so
# the form never sees them and the visibility stays the stored one.
#
# The form applies the fields in the order they are sent, and a new channel resets the visibility to its own default, which
# is public. So the visibility has to follow the channel, or an internal note would become a public reply.
class FormUpdater::ApplyValue::ArticleType < FormUpdater::ApplyValue::Base
  UNAVAILABLE_TYPES = %w[note email].freeze

  def can_handle_field?(field:, field_attribute:)
    field == 'articleType'
  end

  def map_value(field:, config:)
    result[field][:value] = UNAVAILABLE_TYPES.include?(config['value']) ? 'phone' : config['value']

    result['internal'] = result.delete('internal') if result.key?('internal')
  end
end
