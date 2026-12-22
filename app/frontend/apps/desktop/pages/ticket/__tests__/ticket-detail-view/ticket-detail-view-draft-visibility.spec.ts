// Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

import { getNode } from '@formkit/core'
import { omit } from 'lodash-es'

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

type StoredReply = { text: string; internal: boolean }

// The server always brings the phone type, followed by the visibility (FormUpdater::ApplyValue::ArticleType). The other way
//   around, opening the reply would reset the visibility to public.
const storedReply = ({ text, internal }: StoredReply) => ({
  formUpdater: {
    fields: {
      ...ticketFields,
      articleType: { value: 'phone' },
      internal: { value: internal },
      body: { value: text },
    },
    flags: { newArticlePresent: true },
  },
})

// Zammad leaves blank values out of a shared draft, so a public one says nothing about the visibility.
const sharedDraft = (draft: StoredReply) => {
  const { formUpdater } = storedReply(draft)
  if (draft.internal) return { formUpdater }

  return { formUpdater: { ...formUpdater, fields: omit(formUpdater.fields, 'internal') } }
}

const withoutReply = (newArticlePresent: boolean) => ({
  formUpdater: { fields: ticketFields, flags: { newArticlePresent } },
})

// The server brings a draft exactly once. Answering with it again would hide a visibility that got lost
//   the first time.
const answerOnceWith = (draft: StoredReply) => {
  let answered = false

  mockFormUpdaterQuery(() => {
    if (answered) return withoutReply(true)
    answered = true

    return sharedDraft(draft)
  })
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
    mockFormUpdaterQuery(({ meta }) =>
      answer && meta.initial ? storedReply(answer) : withoutReply(Boolean(answer)),
    )

    const view = await visitView('/tickets/1')
    await formNode()?.settled

    return view
  }

  // Any change asks the server again, which then answers with the stored text.
  const applyDraft = async (draft: StoredReply) => {
    answerOnceWith(draft)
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

  describe.each([{ internal: true }, { internal: false }])(
    'internal: $internal',
    ({ internal }) => {
      const draft = { text: 'stored text', internal }
      const expected = { type: 'phone', internal }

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

      it('is kept when the open reply uses another channel', async () => {
        mockTicketQuery({ ticket: createDummyTicket({ articleType: 'sms' }) })

        const view = await openTicket()
        await view.events.click(await view.findByTestId('ticket-detail-show-article-form-button'))
        await view.findByRole('textbox', { name: 'Text' })
        await formNode()?.settled

        formNode()?.find('articleType', 'name')?.input('sms', false)
        await formNode()?.settled
        expect(formNode()?.find('articleType', 'name')?.value).toBe('sms')

        await applyDraft(draft)

        expect(await sentArticle(view)).toMatchObject(expected)
      }, 20_000)

      it('is kept when the ticket is opened with a stored reply', async () => {
        await openTicket(draft)

        // The editor of the test environment is a stand-in that drops a restored text, so this does not send the reply.
        await vi.waitFor(() =>
          expect(formNode()?.find('articleType', 'name')?.value).toBe(expected.type),
        )
        expect(formNode()?.find('internal', 'name')?.value).toBe(expected.internal)
      }, 20_000)
    },
  )

  it('becomes internal when an internal draft follows a public one', async () => {
    const view = await openTicket()
    await applyDraft({ text: 'first text', internal: false })
    await applyDraft({ text: 'second text', internal: true })

    expect(await sentArticle(view)).toMatchObject({ type: 'phone', internal: true })
  }, 20_000)

  // The same as before the upgrade, and the safe way around: the agent has to open up the reply.
  it('stays internal when a public draft follows an internal one', async () => {
    const view = await openTicket()
    await applyDraft({ text: 'first text', internal: true })
    await applyDraft({ text: 'second text', internal: false })

    expect(await sentArticle(view)).toMatchObject({ type: 'phone', internal: true })
  }, 20_000)
})
