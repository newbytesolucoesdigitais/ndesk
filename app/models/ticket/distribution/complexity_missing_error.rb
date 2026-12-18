# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Raised when a macro tries to hand a ticket over to the N2 without a complexity. Goes to the client as
# `unprocessable_content: ENTITY`, so the frontend can tell this error apart from the other save errors.
class Ticket::Distribution::ComplexityMissingError < Exceptions::UnprocessableContent
  ENTITY = 'ticket_distribution.complexity_missing'.freeze

  attr_reader :tickets

  # The tickets are given where several are checked at once. Without them, it is about the ticket on the screen.
  def initialize(tickets: [])
    super(__('Fill in the complexity before handing over.'), ENTITY)

    @tickets = tickets
  end
end
