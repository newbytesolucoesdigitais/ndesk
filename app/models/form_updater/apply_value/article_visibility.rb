# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# NDesk: since Zammad 7.3, the classic desktop app always stores the visibility of a started reply, as the text of its
# hidden field: 'true', or empty for public and for every customer. The new apps continue that reply, but their mutation
# only takes a boolean, so a customer could not send it.
class FormUpdater::ApplyValue::ArticleVisibility < FormUpdater::ApplyValue::Base
  def can_handle_field?(field:, field_attribute:)
    field == 'internal'
  end

  def map_value(field:, config:)
    result[field][:value] = ActiveModel::Type::Boolean.new.cast(config['value']) || false
  end
end
