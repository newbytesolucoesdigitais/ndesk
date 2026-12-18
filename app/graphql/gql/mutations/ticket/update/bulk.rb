# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

module Gql::Mutations
  class Ticket::Update::Bulk < BaseMutation
    include Gql::Mutations::Ticket::Concerns::HandlesGroup

    description 'Bulk-update tickets.'

    argument :selector, Gql::Types::Input::Ticket::Bulk::SelectorInputType, description: 'The selector for bulk ticket update.'
    argument :perform, Gql::Types::Input::Ticket::Bulk::PerformInputType, description: 'The bulk update action to be performed on the selected tickets.'

    field :async, Boolean, description: 'Whether the update is being processed asynchronously. This will be true if the number of tickets exceeds the defined threshold.'
    field :total, Integer, description: 'Total number of tickets selected for update.'

    field :failed_count, Integer, null: true, description: ''
    field :inaccessible_ticket_ids, [GraphQL::Types::ID], null: true, description: 'Tickets that are no longer accessible to the user.'
    field :invalid_ticket_ids, [GraphQL::Types::ID], null: true, description: 'Tickets that failed to update due to validation errors or other issues.'

    requires_permission 'ticket.agent'

<<<<<<< be41b66e96267be9c35eda540e25cdde30b0b1b9
    def resolve(tickets:, input:, macro: nil)
      return group_has_no_email_error if !group_has_email?(input: input)

      # Refused before the first write, not by the action in the middle of the batch: the rollback would undo the writes of
      # the previous tickets, but their events would stay in the EventBuffer and be dispatched at the end of the request.
      errors = invalid_mode_errors(macro, tickets).presence || complexity_missing_errors(macro, tickets, input)
      return { errors: } if errors.any?

      execute_transaction(tickets, macro:, input:) do |ticket|
        Service::Ticket::Update
          .new(current_user: context.current_user)
          .execute(ticket: ticket, ticket_data: input, skip_validators: Service::Ticket::Update::Validator.exceptions, macro:)
=======
    def resolve(selector:, perform:)
      if perform[:input]
        Gql::Types::Input::Ticket::UpdateInputType.merge_object_attribute_values!(perform[:input])
>>>>>>> 4da8472dda2ec0fc509b9be51b7c2981b09c3e9b
      end

      return group_has_no_email_error if !group_has_email?(input: perform[:input])

      result = Service::Ticket::Bulk::DispatchUpdate
        .with_current_user(context.current_user)
        .execute(selector:, perform:)

      convert_to_global_ids(result)
    end

<<<<<<< be41b66e96267be9c35eda540e25cdde30b0b1b9
    def execute_transaction(tickets, macro: nil, input: {}, &)
      errors = nil

      ActiveRecord::Base.transaction do
        tickets = ::Ticket::Distribution::MacroGuard.lock_for(macro, tickets)

        # Checked again on what the lock has read, and before the first write. With the rows locked it cannot change anymore.
        errors = complexity_missing_errors(macro, tickets, input).presence
        next if errors

        tickets.each(&)
      rescue => e
        raise e if !e.try(:record)
=======
    private

    def convert_to_global_ids(result)
      %i[invalid_tickets inaccessible_tickets].each do |key|
        tickets = result.delete(key)
        next if !tickets
>>>>>>> 4da8472dda2ec0fc509b9be51b7c2981b09c3e9b

        result["#{key.to_s.singularize}_ids"] = tickets.map(&:to_gid)
      end

      result
    end

    private

    def invalid_mode_errors(macro, tickets)
      return [] if !::Ticket::Distribution::MacroGuard.invalid_mode?(macro)

      error = ::Ticket::Distribution::InvalidModeError.new

      tickets.map { |ticket| { failed_ticket: ticket, message: error.message, error_type: error.class.to_s } }
    end

    def complexity_missing_errors(macro, tickets, input)
      ::Ticket::Distribution::MacroGuard.tickets_missing_complexity(macro, tickets, input:).map do |ticket|
        error = ::Ticket::Distribution::ComplexityMissingError.new

        { failed_ticket: ticket, message: error.message, error_type: error.class.to_s }
      end
    end
  end
end
