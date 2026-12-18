# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Service::Ticket::Bulk::DispatchUpdate < Service::Base
  BACKGROUND_UPDATE_THRESHOLD = ENV.fetch('ZAMMAD_UI_BULK_BACKGROUND_UPDATE_THRESHOLD', 20).to_i

  requires_current_user!

  attr_reader :selector, :perform

  def initialize(selector:, perform:)
    @selector = selector
    @perform  = perform
  end

  def execute
    refuse_distribution!

    background_update? ? schedule_background_update : perform_update_now
  end

  private

  # NDesk (NDESK-70, docs/distribuicao/adr/0003): the distribution macro refuses the whole batch before the first write,
  # and before a background job exists. Each ticket is written in a transaction of its own, so a refusal in the middle
  # would leave the batch half applied. What changes after this check is refused by the action, for that ticket only.
  def refuse_distribution!
    guard = ::Ticket::Distribution::MacroGuard
    macro = perform[:macro]

    return if !guard.distributes?(macro)
    raise ::Ticket::Distribution::InvalidModeError if guard.invalid_mode?(macro)

    missing = guard.tickets_missing_complexity(macro, ::Ticket.where(id: ticket_ids), input: perform[:input])

    # Tickets the agent may not update are reported as inaccessible by the update itself.
    refused = missing.select { |ticket| TicketPolicy.new(current_user, ticket).agent_update_access? }

    raise ::Ticket::Distribution::ComplexityMissingError.new(tickets: refused) if refused.any?
  end

  def ticket_ids
    @ticket_ids ||= Service::Ticket::Bulk::Selector
      .with_current_user(current_user)
      .execute(selector:)
  end

  def schedule_background_update
    Gql::Subscriptions::User::Current::Ticket::BulkUpdateStatusUpdates
      .trigger(
        { status: 'pending', total: ticket_ids.size },
        scope: current_user.id
      )

    TicketBulkUpdateJob.perform_later(user: current_user, ticket_ids:, perform:)

    { async: true, total: ticket_ids.size }
  end

  def perform_update_now
    Service::Ticket::Bulk::UpdateInline
      .with_current_user(current_user)
      .execute(ticket_ids:, perform:)
  end

  def background_update?
    ticket_ids.size >= BACKGROUND_UPDATE_THRESHOLD
  end
end
