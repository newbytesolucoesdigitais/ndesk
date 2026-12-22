// Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

import { computed, type Ref } from 'vue'

import { useTicketView } from '#shared/entities/ticket/composables/useTicketView.ts'
import type { TicketById } from '#shared/entities/ticket/types.ts'
import type { AppSpecificTicketArticleType } from '#shared/entities/ticket-article/action/plugins/types.ts'

export const useArticleReply = (
  ticket: Ref<TicketById>,
  ticketArticleTypes: Ref<AppSpecificTicketArticleType[]>,
) => {
  const { isTicketCustomer } = useTicketView(ticket)

  // NDesk: agents answer by phone call only. Email and note are hidden in their plugins as well.
  const allowedArticleTypes = computed(() => (isTicketCustomer.value ? ['web'] : ['phone']))

  const availableArticleTypes = computed(() => {
    const filtered = ticketArticleTypes.value.filter((type) =>
      allowedArticleTypes.value.includes(type.value),
    )

    return filtered.map((type) => ({
      articleType: type.value,
      label: type.buttonLabel,
      icon: type.icon,
      performReply: (() =>
        type.performReply?.(ticket.value)) as AppSpecificTicketArticleType['performReply'],
    }))
  })

  const agentReplyArticleType = computed(() =>
    availableArticleTypes.value.find((t) => t.articleType === 'phone'),
  )

  const customerReplyArticleType = computed(() =>
    availableArticleTypes.value.find((t) => t.articleType === 'web'),
  )

  const defaultArticleType = computed(() =>
    isTicketCustomer.value ? customerReplyArticleType.value : agentReplyArticleType.value,
  )

  return { agentReplyArticleType, customerReplyArticleType, defaultArticleType }
}
