# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

Nchat::Outcome = Data.define(:status, :reason) do
  def self.applied
    new(status: 'applied', reason: nil)
  end

  def self.ignored(reason)
    new(status: 'ignored', reason:)
  end

  def self.review(reason)
    new(status: 'review', reason:)
  end
end
