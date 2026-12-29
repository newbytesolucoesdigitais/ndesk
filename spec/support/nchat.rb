# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

module NchatHelper
  # Behind the back of the model, so that this process keeps the old state in the cache of its settings.
  def switch_nchat_off_elsewhere
    Setting.get('nchat_integration')
    Setting.where(name: 'nchat_integration').update_all(state_current: { value: false }) # rubocop:disable Rails/SkipsModelValidations
  end
end

RSpec.configure do |config|
  config.include NchatHelper
end

# A column which existed before the integration keeps the length it was created with.
RSpec.shared_context 'with a limited idcaixa column' do |limit|
  before do
    ActiveRecord::Base.connection.change_column(:organizations, :idcaixa, :string, limit:)
    Organization.reset_column_information
  end

  # The rollback restores the column, but not what Rails read from it in the meantime.
  after do
    Organization.reset_column_information
    ActiveRecord::Base.connection.clear_cache!
  end
end
