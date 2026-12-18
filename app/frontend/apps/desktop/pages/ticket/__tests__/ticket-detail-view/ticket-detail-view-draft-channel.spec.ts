// Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

import { getNode } from '@formkit/core'

import { visitView } from '#tests/support/components/visitView.ts'
import { mockPermissions } from '#tests/support/mock-permissions.ts'

import { mockFormUpdaterQuery } from '#shared/components/Form/graphql/queries/formUpdater.mocks.ts'
import { waitForTicketUpdateMutationCalls } from '#shared/entities/ticket/graphql/mutations/update.mocks.ts'
import { mockTicketQuery } from '#shared/entities/ticket/graphql/queries/ticket.mocks.ts'
import { createDummyTicket } from '#shared/entities/ticket-article/__tests__/mocks/ticket.ts'

import { mockLinkListQuery } from '#desktop/entities/link/graphql/queries/linkList.mocks.ts'

const ticketFields = {
  group_id: {
    options: [
      { value: 1, label: 'Users' },
      { value: 2, label: 'test group' },
    ],
  },
  owner_id: { options: [{ value: 3, label: 'Test Admin Agent' }] },
  state_id: {
    options: [
      { value: 4, label: 'closed' },
      { value: 2, label: 'open' },
    ],
  },
  pending_time: { show: false },
  priority_id: {
    options: [
      { value: 1, label: '1 low' },
      { value: 2, label: '2 normal' },
      { value: 3, label: '3 high' },
    ],
  },
}

const draftAnswer = (type: string, internal: boolean) => ({
  formUpdater: {
    fields: {
      ...ticketFields,
      articleType: { value: type },
      internal: { value: internal },
      body: { value: 'text of the draft' },
    },
    flags: { newArticlePresent: true },
  },
})

const bodyValue = () => getNode('form-ticket-edit-1')?.find('body', 'name')?.value

// NDesk: agents only reply by phone. A stored text of another type is sent by phone, too, but it keeps its visibility:
//   an internal note must never reach the customer.
describe.each([
  { type: 'note', internal: true },
  { type: 'note', internal: false },
  { type: 'email', internal: false },
])('stored text of the type $type (internal: $internal)', ({ type, internal }) => {
  beforeEach(() => {
    mockPermissions(['ticket.agent'])
    mockLinkListQuery({ linkList: [] })
    mockTicketQuery({ ticket: createDummyTicket() })
  })

  it('is sent by phone when a shared draft brings it', async () => {
    mockFormUpdaterQuery({
      formUpdater: { fields: ticketFields, flags: { newArticlePresent: false } },
    })

    const view = await visitView('/tickets/1')
    await getNode('form-ticket-edit-1')?.settled

    await view.events.click(await view.findByTestId('ticket-detail-show-article-form-button'))
    const editor = await view.findByRole('textbox', { name: 'Text' })
    await getNode('form-ticket-edit-1')?.settled

    mockFormUpdaterQuery(draftAnswer(type, internal))
    await view.events.type(editor, 'x')

    await vi.waitFor(() => expect(bodyValue()).toContain('text of the draft'), { timeout: 8000 })
    await getNode('form-ticket-edit-1')?.settled

    await view.events.click(view.getByRole('button', { name: 'Update' }))
    const calls = await waitForTicketUpdateMutationCalls()

    expect(calls.at(-1)?.variables.input.article).toMatchObject({ type: 'phone', internal })
  }, 20_000)

  it('is sent by phone when the ticket is opened with it', async () => {
    mockFormUpdaterQuery(draftAnswer(type, internal))

    const view = await visitView('/tickets/1')
    await getNode('form-ticket-edit-1')?.settled
    await vi.waitFor(() => expect(bodyValue()).toContain('text of the draft'), { timeout: 8000 })
    await getNode('form-ticket-edit-1')?.settled

    await view.events.click(view.getByRole('button', { name: 'Update' }))
    const calls = await waitForTicketUpdateMutationCalls()

    expect(calls.at(-1)?.variables.input.article).toMatchObject({ type: 'phone', internal })
  }, 20_000)
})
