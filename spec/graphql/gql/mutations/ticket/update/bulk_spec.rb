# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

# What a bulk update does is covered by spec/services/service/ticket/bulk/ and
#   spec/jobs/ticket_bulk_update_job_spec.rb — this covers the GraphQL surface only: how the
#   result is mapped to IDs, and the payload.
RSpec.describe Gql::Mutations::Ticket::Update::Bulk, :aggregate_failures, type: :graphql do
  let(:query) do
    <<~QUERY
      mutation ticketUpdateBulk($selector: TicketBulkSelectorInput!, $perform: TicketBulkPerformInput!) {
        ticketUpdateBulk(selector: $selector, perform: $perform) {
          async
          total
          failedCount
          inaccessibleTicketIds
          invalidTicketIds
        }
      }
    QUERY
  end
  let(:agent)         { create(:agent, groups: [ Group.find_by(name: 'Users')]) }
  let(:customer)      { create(:customer) }
  let(:user)          { agent }
  let(:group)         { agent.groups.first }
  let(:ticket1)       { create(:ticket, title: 'Ticket 1', group: agent.groups.first, customer: customer) }
  let(:ticket2)       { create(:ticket, title: 'Ticket 2', group: agent.groups.first, customer: customer) }
  let(:input_payload) { { title: 'Ticket Bulk Update Mutation Test' } }
  let(:selector)      { { entityIds: [gql.id(ticket1), gql.id(ticket2)] } }
  let(:perform)       { { input: input_payload } }
  let(:variables)     { { selector:, perform: } }

  let(:expected_response) do
    { async: false, total: 2, failedCount: nil, inaccessibleTicketIds: nil, invalidTicketIds: nil }
      .with_indifferent_access
  end

  context 'when updating a ticket' do

    context 'with an agent', authenticated_as: :agent do
      let(:expected_response) do
        { async: false, total: 2, failedCount: 0, inaccessibleTicketIds: [], invalidTicketIds: [] }
          .with_indifferent_access
      end

      it 'updates the attributes' do
        gql.execute(query, variables: variables)
        expect(gql.result.data).to eq(expected_response)
        expect(ticket1.reload).to have_attributes(title: 'Ticket Bulk Update Mutation Test')
      end

      context 'with object attribute values' do
        let(:input_payload) do
          { title: 'Ticket Bulk Update Mutation Test', objectAttributeValues: [] }
        end

        it 'updates the attributes' do
          gql.execute(query, variables: variables)
          expect(gql.result.data).to eq(expected_response)
          expect(ticket1.reload).to have_attributes(title: 'Ticket Bulk Update Mutation Test')
        end

        context 'with a custom object attribute', db_strategy: :reset do
          let(:other_customer) { create(:customer) }
          let(:object_attribute) do
            screens = { create: { 'admin.organization': { shown: true, required: false } } }
            create(:object_manager_attribute_text, object_name: 'Ticket', screens: screens).tap do |_oa|
              ObjectManager::Attribute.migration_execute
            end
          end
          let(:input_payload) do
            {
              title:                 'Ticket Bulk Update Mutation Test',
              objectAttributeValues: [
                { name: object_attribute.name, value: 'object_attribute_value' },
                { name: 'customer_id',         value: other_customer.id },
              ],
            }
          end

          it 'applies the custom attribute and drops the internal one' do
            gql.execute(query, variables: variables)

            expect(gql.result.data).to eq(expected_response)
            expect(ticket1.reload.public_send(object_attribute.name)).to eq('object_attribute_value')
            expect(ticket1.reload.customer_id).to eq(customer.id)
          end
        end
      end

      context 'when a ticket update fails' do
        before do
          allow(Service::Ticket::Update).to receive(:execute).and_wrap_original do |m, *args, **kwargs|
            if kwargs[:ticket].title == 'Ticket 2'
              raise ActiveRecord::RecordNotSaved.new('test failure during update of second ticket', ticket2)
            end

            m.call(*args, **kwargs)
          end
        end

        let(:expected_response) do
          { async: false, total: 2, failedCount: 1, inaccessibleTicketIds: [], invalidTicketIds: [gql.id(ticket2)] }
            .with_indifferent_access
        end

        it 'rolls back the affected ticket only' do
          gql.execute(query, variables: variables)
          expect(gql.result.data).to eq(expected_response)
          expect(ticket1.reload).to have_attributes(title: 'Ticket Bulk Update Mutation Test')
          expect(ticket2.reload).to have_attributes(title: 'Ticket 2')
        end
      end

      context 'when permission is denied for one ticket' do
        before do
          allow_any_instance_of(TicketPolicy).to receive(:agent_update_access?).and_wrap_original do |m, *args|
            ticket = m.receiver.record
            if ticket.title == 'Ticket 2'
              false
            else
              m.call(*args)
            end
          end
        end

        let(:expected_response) do
          { async: false, total: 2, failedCount: 1, inaccessibleTicketIds: [gql.id(ticket2)], invalidTicketIds: [] }
            .with_indifferent_access
        end

        it 'categorizes permission failures as inaccessible' do
          gql.execute(query, variables: variables)
          expect(gql.result.data).to eq(expected_response)
          expect(ticket1.reload).to have_attributes(title: 'Ticket Bulk Update Mutation Test')
          expect(ticket2.reload).to have_attributes(title: 'Ticket 2')
        end
      end

      context 'with a macro' do
        let(:new_title) { Faker::Lorem.word }
        let(:macro)     { create(:macro, perform: { 'ticket.title' => { 'value' => new_title } }) }

        let(:variables) do
          {
            selector: {
              entityIds: [gql.id(ticket1), gql.id(ticket2)],
            },
            perform:  {
              input:   input_payload,
              macroId: gql.id(macro)
            }
          }
        end

        it 'applies the macro' do
          gql.execute(query, variables:)

          expect(ticket1.reload).to have_attributes(title: new_title)
        end

        context 'when only macroId is provided (no input)' do
          let(:variables) do
            {
              selector: {
                entityIds: [gql.id(ticket1), gql.id(ticket2)],
              },
              perform:  {
                macroId: gql.id(macro)
              }
            }
          end

          it 'applies the macro without crashing' do
            gql.execute(query, variables:)

            expect(ticket1.reload).to have_attributes(title: new_title)
            expect(ticket2.reload).to have_attributes(title: new_title)
          end
        end
      end

      context 'with an article payload' do
        let(:input_payload) do
          {
            article: {
              body: 'bulk note body',
              type: 'note',
            }
          }
        end

        it 'creates a note on every selected ticket' do
          expect { gql.execute(query, variables:) }
            .to change(Ticket::Article, :count).by(2)

          expect(ticket1.reload.articles.last.body).to eq('bulk note body')
          expect(ticket1.articles.last.type.name).to eq('note')
          expect(ticket2.reload.articles.last.body).to eq('bulk note body')
          expect(ticket2.articles.last.type.name).to eq('note')
        end

        context 'when dispatched asynchronously', performs_jobs: true do
          before do
            stub_const('Service::Ticket::Bulk::DispatchUpdate::BACKGROUND_UPDATE_THRESHOLD', 1)
          end

          it 'creates a note on every selected ticket' do
            expect do
              perform_enqueued_jobs do
                gql.execute(query, variables:)
                expect(gql.result.data).to include(async: true, total: 2)
              end
            end.to change(Ticket::Article, :count).by(2)

            expect(ticket1.reload.articles.last.body).to eq('bulk note body')
            expect(ticket1.articles.last.type.name).to eq('note')
            expect(ticket2.reload.articles.last.body).to eq('bulk note body')
            expect(ticket2.articles.last.type.name).to eq('note')
          end
        end
      end

      context 'with a ticket distribution macro', db_strategy: :reset do
        include_context 'with ticket distribution complexity'

        let(:n2_a)    { create(:agent, groups: [group]) }
        let(:n2_b)    { create(:agent, groups: [group]) }
        let(:ticket1) { create(:ticket, group:, customer:, owner: agent, title: 'Ticket 1', complexidades: 'moderado') }
        let(:ticket2) { create(:ticket, group:, customer:, owner: agent, title: 'Ticket 2', complexidades: 'moderado') }

        let(:distribution_perform) do
          {
            'distribution.ticket_distribution' => { 'value' => 'handover' },
            'article.note'                     => { 'subject' => 'Repasse', 'body' => 'Análise prévia', 'internal' => 'false' },
          }
        end
        let(:macro) { create(:macro, perform: distribution_perform) }

        let(:refusal) { 'Fill in the complexity before handing over.' }

        # The refusal comes as user errors, which the query of the other examples does not select.
        let(:query) do
          <<~QUERY
            mutation ticketUpdateBulk($selector: TicketBulkSelectorInput!, $perform: TicketBulkPerformInput!) {
              ticketUpdateBulk(selector: $selector, perform: $perform) {
                async
                total
                failedCount
                inaccessibleTicketIds
                invalidTicketIds
                errors {
                  message
                }
              }
            }
          QUERY
        end

        let(:variables) do
          {
            selector: { entityIds: [gql.id(ticket1), gql.id(ticket2)] },
            perform:  { input: input_payload, macroId: gql.id(macro) }
          }
        end

        before do
          create(:ticket_distribution_member, user: n2_a)
          create(:ticket_distribution_member, user: n2_b)
        end

        def with_perform(**changes)
          variables.merge(perform: variables[:perform].merge(changes))
        end

        def complexity_input(value)
          input_payload.merge(objectAttributeValues: [{ name: 'complexidades', value: }])
        end

        def expect_refusal(message, *tickets)
          names = tickets.map { |ticket| "Ticket##{ticket.number} - #{ticket.title}" }

          expect(gql.result.data[:errors].pluck(:message)).to eq([message, *names])
          expect(gql.result.data[:total]).to be_nil
        end

        def expect_nothing_written
          expect([ticket1.reload, ticket2.reload].map(&:owner_id)).to eq([agent.id, agent.id])
          expect([ticket1, ticket2].map(&:title)).to eq(['Ticket 1', 'Ticket 2'])
          expect(Ticket::Article.where(ticket_id: [ticket1.id, ticket2.id])).to be_empty
          expect(EventBuffer.list('transaction')).to be_empty
        end

        it 'refuses the whole batch before writing anything when a ticket has no complexity' do
          ticket2.update!(complexidades: nil)
          variables
          EventBuffer.reset('transaction')

          gql.execute(query, variables:)

          expect_refusal(refusal, ticket2)
          expect_nothing_written
        end

        it 'names only the first tickets of a large batch' do
          stub_const("#{described_class}::MAX_NAMED_TICKETS", 1)

          gql.execute(query, variables: with_perform(input: complexity_input('')))

          expect(gql.result.data[:errors].pluck(:message)).to eq([refusal, "Ticket##{ticket1.number} - Ticket 1", '…'])
        end

        it 'does not refuse the batch because of a ticket the agent may not change', :aggregate_failures do
          foreign = create(:ticket, group: create(:group), customer:, title: 'Foreign', complexidades: nil)

          gql.execute(query, variables: variables.merge(selector: { entityIds: [gql.id(ticket1), gql.id(foreign)] }))

          expect(gql.result.data).to include(errors: nil, total: 2, failedCount: 1, inaccessibleTicketIds: [gql.id(foreign)])
          expect(ticket1.reload.owner_id).to be_in([n2_a.id, n2_b.id])
        end

        it 'does not name a ticket the agent may change, but not read' do
          hidden = create(:ticket, group: create(:group), customer:, title: 'Hidden', complexidades: nil)
          agent.group_ids_access_map = agent.group_ids_access_map.merge(hidden.group_id => 'change')
          ticket2.update!(complexidades: nil)

          gql.execute(query, variables: variables.merge(selector: { entityIds: [gql.id(ticket1), gql.id(ticket2), gql.id(hidden)] }))

          expect(gql.result.data[:errors].pluck(:message)).to eq([refusal, "Ticket##{ticket2.number} - Ticket 2", '…'])
        end

        it 'refuses the whole batch before writing anything when the macro has the action saved as invalid' do
          macro.update_columns(perform: { 'distribution.ticket_distribution' => nil })
          variables
          EventBuffer.reset('transaction')

          gql.execute(query, variables:)

          expect_refusal('The ticket distribution action of this macro is invalid. Ask an administrator to fix the macro.')
          expect_nothing_written
        end

        it 'refuses only the ticket that lost its complexity after the check of the batch' do
          variables

          allow(Ticket::Distribution::MacroGuard).to receive(:tickets_missing_complexity).and_wrap_original do |original, *args, **kwargs|
            original.call(*args, **kwargs).tap { Ticket.where(id: ticket2.id).update_all(complexidades: nil) }
          end

          gql.execute(query, variables:)

          expect(gql.result.data).to include(failedCount: 1, invalidTicketIds: [gql.id(ticket2)])
          expect(ticket1.reload.owner_id).to be_in([n2_a.id, n2_b.id])
          expect(ticket2.reload).to have_attributes(owner_id: agent.id, title: 'Ticket 2')
          expect(Ticket::Article.where(ticket_id: ticket2.id)).to be_empty
        end

        it 'sends the tickets to different N2, the second one seeing the load of the first' do
          gql.execute(query, variables:)

          expect(gql.result.data).to include(expected_response)
          expect([ticket1.reload.owner_id, ticket2.reload.owner_id]).to contain_exactly(n2_a.id, n2_b.id)
          expect(Ticket::Article.where(ticket_id: ticket1.id).count).to eq(1)
          expect(Ticket::Article.where(ticket_id: ticket2.id).count).to eq(1)
        end

        it 'does not refuse a complexity written by the input of the same mutation' do
          ticket1.update!(complexidades: nil)
          ticket2.update!(complexidades: nil)

          gql.execute(query, variables: with_perform(input: complexity_input('facil')))

          expect(gql.result.data).to include(expected_response)
          expect([ticket1.reload.complexidades, ticket2.reload.complexidades]).to eq(%w[facil facil])
          expect([ticket1.owner_id, ticket2.owner_id]).to contain_exactly(n2_a.id, n2_b.id)
        end

        it 'refuses when the input clears the complexity of a ticket that has one' do
          vars = with_perform(input: complexity_input(''))
          EventBuffer.reset('transaction')

          gql.execute(query, variables: vars)

          expect_refusal(refusal, ticket1, ticket2)
          expect_nothing_written
        end

        it 'lets what the macro writes win over the input, as the macro runs after it' do
          writing_macro = create(:macro, perform: distribution_perform.merge('ticket.complexidades' => { 'value' => 'facil' }))

          gql.execute(query, variables: with_perform(input: complexity_input(''), macroId: gql.id(writing_macro)))

          expect(gql.result.data).to include(expected_response)
          expect([ticket1.reload.complexidades, ticket2.reload.complexidades]).to eq(%w[facil facil])
        end

        it 'does not ask for the complexity with a macro without the distribution' do
          other_macro = create(:macro, perform: { 'ticket.title' => { 'value' => 'changed by the macro' } })
          ticket2.update!(complexidades: nil)

          gql.execute(query, variables: with_perform(macroId: gql.id(other_macro)))

          expect(gql.result.data).to include(expected_response)
          expect(ticket2.reload.title).to eq('changed by the macro')
        end

        it 'does not ask for the complexity without a macro' do
          ticket2.update!(complexidades: nil)

          gql.execute(query, variables: variables.merge(perform: { input: input_payload }))

          expect(gql.result.data).to include(expected_response)
          expect(ticket2.reload.title).to eq('Ticket Bulk Update Mutation Test')
        end

        context 'when the batch is large enough for the background job', performs_jobs: true do
          before { stub_const('Service::Ticket::Bulk::DispatchUpdate::BACKGROUND_UPDATE_THRESHOLD', 1) }

          it 'refuses before enqueuing the job' do
            ticket2.update!(complexidades: nil)
            variables
            EventBuffer.reset('transaction')

            expect { gql.execute(query, variables:) }.not_to have_enqueued_job(TicketBulkUpdateJob)

            expect_refusal(refusal, ticket2)
            expect_nothing_written
          end

          it 'distributes the tickets in the job' do
            perform_enqueued_jobs(only: TicketBulkUpdateJob) { gql.execute(query, variables:) }

            expect(gql.result.data).to include(async: true, total: 2)
            expect([ticket1.reload.owner_id, ticket2.reload.owner_id]).to contain_exactly(n2_a.id, n2_b.id)
          end
        end
      end
    end

    context 'with a customer', authenticated_as: :customer do
      it 'raises an error' do
        gql.execute(query, variables: variables)
        expect(gql.result.error_type).to eq(Exceptions::Forbidden)
      end
    end
  end

  describe 'selector validation', authenticated_as: :agent do
    let(:ticket_ids)    { nil }
    let(:overview_id)   { nil }
    let(:search_query)  { nil }
    let(:search_filter) { nil }
    let(:selector)      { { entityIds: ticket_ids, overviewId: overview_id, searchQuery: search_query, searchFilter: search_filter } }

    before do
      allow_any_instance_of(described_class).to receive(:resolve)
    end

    context 'when no arguments are provided' do
      it 'raises an error' do
        gql.execute(query, variables:)

        expect(gql.result.error)
          .to include(message: 'Exactly one of entity_ids, overview_id, or pair of search_query and/or search_filter must be provided.')
      end
    end

    context 'when multiple arguments are provided' do
      let(:ticket_ids)   { [1, 2] }
      let(:search_query) { 'query' }

      it 'raises an error' do
        gql.execute(query, variables:)

        expect(gql.result.error)
          .to include(message: 'Exactly one of entity_ids, overview_id, or pair of search_query and/or search_filter must be provided.')
      end
    end

    context 'when only entity_ids is provided' do
      let(:ticket)     { create(:ticket) }
      let(:ticket_ids) { [gql.id(ticket)] }

      it 'passes ticket internal IDs to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: hash_including(entity_ids: [ticket.id]), perform: anything)

        gql.execute(query, variables:)
      end
    end

    context 'when only overview_id is provided' do
      let(:overview) { create(:overview) }
      let(:overview_id) { gql.id(overview) }

      it 'passes overview to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: hash_including(overview:), perform: anything)

        gql.execute(query, variables:)
      end
    end

    context 'when only search_query is provided' do
      let(:search_query) { 'query' }

      it 'passes search query to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: hash_including(search_query:), perform: anything)

        gql.execute(query, variables:)
      end
    end

    context 'when only search_filter is provided' do
      let(:search_filter) do
        {
          operator:   'AND',
          conditions: [
            {
              name:     'ticket.title',
              operator: 'matches',
              value:    'help',
            },
          ],
        }
      end

      it 'passes search filter to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: hash_including(search_filter:), perform: anything)

        gql.execute(query, variables:)
      end
    end

    context 'when both search_query and search_filter are provided' do
      let(:search_query) { 'query' }

      let(:search_filter) do
        {
          operator:   'AND',
          conditions: [
            {
              name:     'ticket.title',
              operator: 'matches',
              value:    'help',
            },
          ],
        }
      end

      it 'passes both search query and search filter to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: hash_including(search_query:, search_filter:), perform: anything)

        gql.execute(query, variables:)
      end
    end
  end

  describe 'perform validation', authenticated_as: :agent do
    let(:input)    { {} }
    let(:macro_id) { nil }
    let(:perform)  { { input:, macroId: macro_id } }

    before do
      allow_any_instance_of(described_class).to receive(:resolve)
    end

    context 'when no performs provided' do
      it 'raises an error' do
        gql.execute(query, variables:)

        expect(gql.result.error)
          .to include(message: 'At least one of input or macro_id must be provided.')
      end
    end

    context 'when only input provided' do
      let(:input) { { title: 'New Title' } }

      it 'passes input to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: anything, perform: hash_including(input:))

        gql.execute(query, variables:)
      end
    end

    context 'when only macro_id provided' do
      let(:macro)    { create(:macro) }
      let(:macro_id) { gql.id(macro) }

      it 'passes macro to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: anything, perform: hash_including(macro:))

        gql.execute(query, variables:)
      end
    end

    context 'when both input and macro_id provided' do
      let(:input) { { title: 'New Title' } }
      let(:macro)    { create(:macro) }
      let(:macro_id) { gql.id(macro) }

      it 'passes both input and macro to resolve' do
        expect_any_instance_of(described_class)
          .to receive(:resolve)
          .with(selector: anything, perform: hash_including(input:, macro:))

        gql.execute(query, variables:)
      end
    end
  end
end
