// Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

import { getNode } from '@formkit/core'

import { visitView } from '#tests/support/components/visitView.ts'
import { mockApplicationConfig } from '#tests/support/mock-applicationConfig.ts'
import { mockPermissions } from '#tests/support/mock-permissions.ts'

import {
  mockFormUpdaterQuery,
  waitForFormUpdaterQueryCalls,
} from '#shared/components/Form/graphql/queries/formUpdater.mocks.ts'
import { mockTicketQuery } from '#shared/entities/ticket/graphql/queries/ticket.mocks.ts'
import { createDummyTicket } from '#shared/entities/ticket-article/__tests__/mocks/ticket.ts'

import { clearTicketArticlesLoadedState } from '../composable/useTicketArticlesVariables.ts'

import '#tests/graphql/builders/mocks.ts'

describe('article reply hint note', () => {
  beforeEach(() => {
    mockPermissions(['ticket.agent'])
    clearTicketArticlesLoadedState()
  })
  const makeFormUpdaterOptions = () => ({
    formUpdater: {
      fields: {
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
            { value: 6, label: 'pending close' },
            { value: 3, label: 'pending reminder' },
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
      },
      flags: { newArticlePresent: false },
    },
  })

  const openPhoneReply = async () => {
    mockTicketQuery({
      ticket: createDummyTicket({
        defaultPolicy: { update: true, agentReadAccess: true },
      }),
    })
    mockFormUpdaterQuery(makeFormUpdaterOptions())

    const view = await visitView('/tickets/1', { mockApollo: false })
    await waitForFormUpdaterQueryCalls()
    await getNode('form-ticket-edit-1')?.settled

    await view.events.click(view.getByRole('button', { name: 'Add reply' }))
    return { view }
  }

  // NDesk: agents only reply by phone, and a phone call starts as public.
  it('shows the hint note when ui_ticket_add_article_hint is configured for the current article type and visibility', async () => {
    mockApplicationConfig({
      ui_ticket_add_article_hint: {
        'phone-internal': 'Please keep internal calls concise.',
        'phone-public': 'Attention public call.',
      },
    })

    const { view } = await openPhoneReply()

    expect(await view.findByText('Attention public call.')).toBeVisible()
    expect(view.queryByText('Please keep internal calls concise.')).not.toBeInTheDocument()
  })

  it('does not show the hint note when ui_ticket_add_article_hint has no entry for the current type and visibility', async () => {
    mockApplicationConfig({
      ui_ticket_add_article_hint: {
        'phone-internal': 'Internal call hint.',
        'note-public': 'Public note hint.',
      },
    })

    const { view } = await openPhoneReply()

    expect(await view.findByRole('textbox', { name: 'Text' })).toBeInTheDocument()
    await getNode('form-ticket-edit-1')?.settled

    expect(view.queryByText('Internal call hint.')).not.toBeInTheDocument()
    expect(view.queryByText('Public note hint.')).not.toBeInTheDocument()
  })

  it('updates the hint note when visibility is changed', async () => {
    mockApplicationConfig({
      ui_ticket_add_article_hint: {
        'phone-internal': 'Internal call hint.',
      },
    })

    const { view } = await openPhoneReply()

    expect(view.queryByText('Internal call hint.')).not.toBeInTheDocument()

    await view.events.click(view.getByLabelText('Visibility'))
    await view.events.click(await view.findByRole('option', { selected: false, name: 'Internal' }))

    await getNode('form-ticket-edit-1')?.settled

    expect(await view.findByText('Internal call hint.')).toBeVisible()
  })
})
