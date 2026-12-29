# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# What the admin page shows. The unresolved events come first, so that newer ones cannot hide them.
class Nchat::Overview
  UNRESOLVED_LIMIT = 200
  OTHERS_LIMIT     = 50

  attr_reader :token

  def initialize(token:)
    @token = token
  end

  def as_json(*)
    { url:, token:, counts:, events: events.map { row(it) } }
  end

  private

  def url
    "#{Setting.get('http_type')}://#{Setting.get('fqdn')}#{Rails.configuration.api_path}/integration/nchat"
  end

  def counts
    {
      failed:  Nchat::Event.where(status: 'failed').count,
      review:  Nchat::Event.where(status: 'review').count,
      stalled: Nchat::Event.stalled.count,
    }
  end

  def events
    # Built once: a second one would take another time as the limit of the stalled events.
    unresolved = Nchat::Event.unresolved
    scope      = Nchat::Event.includes(:decided_by)

    scope.merge(unresolved).reorder(:created_at, :id).limit(UNRESOLVED_LIMIT).to_a +
      scope.where.not(id: unresolved.select(:id)).reorder(updated_at: :desc, id: :desc).limit(OTHERS_LIMIT).to_a
  end

  def row(event)
    event.slice(:id, :kind, :account_id, :email, :status, :reason, :created_at)
      .symbolize_keys
      .merge(decided_by: event.decided_by&.fullname, stalled: event.stalled?)
  end
end
