// Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

import { within } from '@testing-library/vue'

import renderComponent, { initializePiniaStore } from '#tests/support/components/renderComponent.ts'

import { mockFormUpdaterQuery } from '#shared/components/Form/graphql/queries/formUpdater.mocks.ts'
import { mockMacrosQuery } from '#shared/graphql/queries/macros.mocks.ts'
import { convertToGraphQLId } from '#shared/graphql/utils.ts'

import TicketBulkEditFlyout from '#desktop/components/Ticket/TicketBulkEditFlyout/TicketBulkEditFlyout.vue'
import {
  mockTicketUpdateBulkMutation,
  waitForTicketUpdateBulkMutationCalls,
} from '#desktop/entities/ticket/graphql/mutations/updateBulk.mocks.ts'

// NDesk: the distribution macro refuses the whole batch when a ticket has no complexity, and the agent has to see it
//   (docs/distribuicao/adr/0003).
describe('refused ticket distribution', () => {
  it('shows the reason and the tickets instead of a success message', async () => {
    initializePiniaStore()

    mockFormUpdaterQuery({ formUpdater: { fields: {} } })
    mockMacrosQuery({ macros: [{ name: 'Hand over', id: convertToGraphQLId('Macro', 1) }] })

    mockTicketUpdateBulkMutation({
      ticketUpdateBulk: {
        async: null,
        total: null,
        failedCount: null,
        inaccessibleTicketIds: null,
        invalidTicketIds: null,
        errors: [
          { message: 'Fill in the complexity before handing over.', field: null, exception: null },
          { message: 'Ticket#48005 - No complexity', field: null, exception: null },
        ],
      },
    })

    const wrapper = renderComponent(TicketBulkEditFlyout, {
      props: {
        currentSelectedTicketCount: 2,
        bulkCount: 0,
        bulkSelector: {
          entityIds: [convertToGraphQLId('Ticket', 1), convertToGraphQLId('Ticket', 2)],
        },
        macrosSelector: { entityIds: [convertToGraphQLId('Group', 1)] },
      },
      form: true,
      router: true,
      store: true,
      global: { stubs: { teleport: true } },
    })

    await wrapper.events.click(await wrapper.findByRole('button', { name: 'Macros' }))

    const menu = await wrapper.findByRole('region', { name: /Macros/ })
    await wrapper.events.click(await within(menu).findByRole('button', { name: 'Hand over' }))

    await waitForTicketUpdateBulkMutationCalls()

    expect(
      await wrapper.findByText('Fill in the complexity before handing over.'),
    ).toBeInTheDocument()
    expect(wrapper.getByText('Ticket#48005 - No complexity')).toBeInTheDocument()
    expect(wrapper.emitted('success')).toBeUndefined()
  })
})
