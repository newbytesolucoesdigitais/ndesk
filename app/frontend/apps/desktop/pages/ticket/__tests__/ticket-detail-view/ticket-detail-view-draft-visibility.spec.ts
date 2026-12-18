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

type StoredReply = { text: string; internal: boolean; internalFirst?: boolean }

// What the server answers for a shared draft or a stored reply. It always brings the phone type
//   (FormUpdater::ApplyValue::ArticleType), and the order of the fields is the one they were stored in.
const storedReply = ({ text, internal, internalFirst = false }: StoredReply) => {
  const visibility = { internal: { value: internal } }
  const type = { articleType: { value: 'phone' } }

  return {
    formUpdater: {
      fields: {
        ...ticketFields,
        ...(internalFirst ? { ...visibility, ...type } : { ...type, ...visibility }),
        body: { value: text },
      },
      flags: { newArticlePresent: true },
    },
  }
}

const formNode = () => getNode('form-ticket-edit-1')
const bodyValue = () => formNode()?.find('body', 'name')?.value

const waitForText = async (text: string) => {
  await vi.waitFor(() => expect(bodyValue()).toContain(text), { timeout: 8000 })
  await formNode()?.settled
}

// NDesk: agents only reply by phone, which starts as public. A stored text has to keep its own visibility, above all an
//   internal note, which must never reach the customer.
describe('visibility of a stored reply', () => {
  beforeEach(() => {
    mockPermissions(['ticket.agent'])
    mockLinkListQuery({ linkList: [] })
    mockTicketQuery({ ticket: createDummyTicket() })
  })

  const openTicket = async (answer?: StoredReply) => {
    mockFormUpdaterQuery(
      answer
        ? storedReply(answer)
        : { formUpdater: { fields: ticketFields, flags: { newArticlePresent: false } } },
    )

    const view = await visitView('/tickets/1')
    await formNode()?.settled

    return view
  }

  // Any change asks the server again, which then answers with the stored text.
  const applyDraft = async (draft: StoredReply) => {
    mockFormUpdaterQuery(storedReply(draft))
    formNode()
      ?.find('group_id', 'name')
      ?.input(formNode()?.find('group_id', 'name')?.value === 1 ? 2 : 1, false)
    await waitForText(draft.text)
  }

  const sentArticle = async (view: Awaited<ReturnType<typeof visitView>>) => {
    await view.events.click(view.getByRole('button', { name: 'Update' }))
    const calls = await waitForTicketUpdateMutationCalls()

    return calls.at(-1)?.variables.input.article
  }

  describe.each([
    { internal: true, internalFirst: false },
    { internal: true, internalFirst: true },
    { internal: false, internalFirst: false },
    { internal: false, internalFirst: true },
  ])('internal: $internal, internal field first: $internalFirst', (stored) => {
    const draft = { text: 'stored text', ...stored }
    const expected = { type: 'phone', internal: stored.internal }

    it('is kept when a draft opens the reply', async () => {
      const view = await openTicket()
      await applyDraft(draft)

      expect(await sentArticle(view)).toMatchObject(expected)
    }, 20_000)

    it('is kept when a draft is applied to an open reply', async () => {
      const view = await openTicket()
      await view.events.click(await view.findByTestId('ticket-detail-show-article-form-button'))
      await view.findByRole('textbox', { name: 'Text' })
      await formNode()?.settled
      await applyDraft(draft)

      expect(await sentArticle(view)).toMatchObject(expected)
    }, 20_000)

    it('is kept when the ticket is opened with a stored reply', async () => {
      const view = await openTicket(draft)
      await waitForText(draft.text)

      expect(await sentArticle(view)).toMatchObject(expected)
    }, 20_000)

    it('is kept when a second draft follows', async () => {
      const view = await openTicket()
      await applyDraft({ text: 'first text', internal: !stored.internal })
      await applyDraft(draft)

      expect(await sentArticle(view)).toMatchObject(expected)
    }, 20_000)
  })
})
