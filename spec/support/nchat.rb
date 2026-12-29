# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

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
