# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

# NDesk: agents only reply by phone in the new apps. The text of a shared draft or of a stored reply can be older than that
# rule, or come from the classic desktop app.
RSpec.describe 'FormUpdater::ApplyValue::ArticleType', type: :model do
  let(:group)  { create(:group, shared_drafts: true) }
  let(:agent)  { create(:agent, groups: [group]) }
  let(:ticket) { create(:ticket, group:) }

  let(:fields) do
    updater = FormUpdater::Updater::Ticket::Edit.new(
      context: { current_user: agent }, relation_fields: [], data: {}, meta:, id: Gql::ZammadSchema.id_from_object(ticket)
    )
    updater.authorized?
    updater.resolve[:fields]
  end

  let(:article) { { 'internal' => true, 'body' => 'stored text', 'type' => 'note' } }

  shared_examples 'replacing the types an agent does not have' do
    [['note', true], ['note', false], ['email', true], ['email', false]].each do |type, internal|
      context "with the type #{type} (internal: #{internal})" do
        let(:article) { { 'body' => 'stored text', 'type' => type, 'internal' => internal } }

        it 'brings phone and leaves the visibility as it was stored', :aggregate_failures do
          expect(fields['articleType']).to eq(value: 'phone')
          expect(fields['internal']).to eq(internal ? { value: true } : public_visibility)
          expect(fields.dig('body', :value)).to include('stored text')
        end
      end
    end

    # The form takes the fields in this order, and a new channel resets the visibility to its own default.
    it 'sends the visibility after the channel, also when it was stored before it' do
      expect(fields.keys & %w[articleType internal]).to eq(%w[articleType internal])
    end

    ['phone', 'web', 'whatsapp message'].each do |type|
      context "with the type #{type}" do
        let(:article) { { 'body' => 'stored text', 'type' => type, 'internal' => true } }

        it 'is not changed', :aggregate_failures do
          expect(fields['articleType']).to eq(value: type)
          expect(fields['internal']).to eq(value: true)
        end
      end
    end
  end

  context 'with a shared draft' do
    # Zammad leaves out blank values of a draft, so a public one does not touch the visibility of the form.
    let(:public_visibility) { nil }

    let(:draft) { create(:ticket_shared_draft_zoom, ticket:, new_article: article, ticket_attributes: {}) }
    let(:meta)  { { dirty_fields: [], form_id: SecureRandom.uuid, additional_data: { 'sharedDraftId' => Gql::ZammadSchema.id_from_object(draft), 'draftType' => 'detail-view' } } }

    include_examples 'replacing the types an agent does not have'
  end

  context 'with a stored reply' do
    let(:public_visibility) { { value: false } }

    let(:taskbar) { create(:taskbar, key: "Ticket-#{ticket.id}", callback: 'TicketZoom', user_id: agent.id, state: { 'article' => article }) }
    let(:meta)    { { initial: true, dirty_fields: [], form_id: SecureRandom.uuid, additional_data: { 'taskbarId' => Gql::ZammadSchema.id_from_object(taskbar) } } }

    include_examples 'replacing the types an agent does not have'
  end
end
