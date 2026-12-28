# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# One lock for every change made by the integration, held until the commit.
module Nchat::Lock
  KEY = Zlib.crc32('ndesk.nchat')

  def self.synchronize
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array(['SELECT pg_advisory_xact_lock(?)', KEY]))

      yield
    end
  end
end
