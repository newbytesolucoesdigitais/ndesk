# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

# NDesk: a reply can be started in the classic desktop app and continued in the new one, as both share the stored state.
RSpec.describe 'FormUpdater::ApplyValue::ArticleVisibility', type: :model do
  let(:group)    { create(:group) }
  let(:customer) { create(:customer) }
  let(:agent)    { create(:agent, groups: [group]) }
  let(:ticket)   { create(:ticket, group:, customer:) }
  let(:taskbar)  { create(:taskbar, key: "Ticket-#{ticket.id}", callback: 'TicketZoom', user_id: user.id, state: { 'article' => article }) }

  let(:fields) do
    updater = FormUpdater::Updater::Ticket::Edit.new(
      context:         { current_user: user },
      relation_fields: [],
      data:            {},
      meta:            { initial: true, dirty_fields: [], form_id: SecureRandom.uuid, additional_data: { 'taskbarId' => Gql::ZammadSchema.id_from_object(taskbar) } },
      id:              Gql::ZammadSchema.id_from_object(ticket)
    )
    updater.authorized?
    updater.resolve[:fields]
  end

  context 'with the reply of a customer' do
    let(:user)    { customer }
    let(:article) { { 'body' => 'stored text', 'internal' => '', 'type' => 'web' } }

    # The classic app stores the empty text of its hidden field, and the mutation of the new apps only takes a boolean.
    it 'brings a public visibility the reply can be sent with', :aggregate_failures do
      expect(fields['internal']).to eq(value: false)
      expect(fields['articleType']).to eq(value: 'web')
    end
  end

  context 'with the reply of an agent' do
    let(:user) { agent }

    [[true, true], ['true', true], [false, false], ['', false], [nil, false]].each do |stored, expected|
      context "when #{stored.inspect} was stored" do
        let(:article) { { 'body' => 'stored text', 'internal' => stored, 'type' => 'phone' } }

        it "brings #{expected}" do
          expect(fields['internal']).to eq(value: expected)
        end
      end
    end
  end
end
