# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'
require 'jobs/trigger_webhook_job/record_payload/base_example'

RSpec.describe TriggerWebhookJob::RecordPayload::Ticket do
  it_behaves_like 'TriggerWebhookJob::RecordPayload backend', :ticket

  describe 'owner payload' do
    # The job builds the payload in the system context; without it a user is reduced to the public attributes.
    subject(:payload) { UserInfo.with_system_context { described_class.new(ticket).generate } }

    # The owner needs access to the group of the ticket: without it, the next article resets the owner.
    let(:group)  { create(:group) }
    let(:owner)  { create(:agent, groups: [group]) }
    let(:ticket) { create(:ticket, owner: owner, group: group) }

    before do
      owner.update!(discord_uid: '123456789012345678')
      create(:ticket_distribution_member, user: owner)
    end

    it 'carries the Discord ID of the owner' do
      expect(payload['owner']['discord_uid']).to eq('123456789012345678')
    end

    # What n8n receives and uses to mention the owner on Discord.
    it 'sends the Discord ID of the owner to the webhook endpoint', :aggregate_failures do
      webhook = build(:webhook, endpoint: 'http://api.example.com/webhook').tap { it.save(validate: false) }
      trigger = create(:trigger, perform: { 'notification.webhook' => { 'webhook_id' => webhook.id } })
      article = create(:ticket_article, ticket:)
      sent    = nil

      allow(IPSocket).to receive(:getaddress).with('api.example.com').and_return('8.8.8.8')
      allow(UserAgent).to receive(:post) do |_url, body, *|
        sent = body
        UserAgent::Result.new(success: true, code: 200)
      end

      TriggerWebhookJob.perform_now(trigger, ticket, article, changes: nil, user_id: nil, execution_type: nil, event_type: nil)

      expect(UserAgent).to have_received(:post)
      expect(sent.deep_stringify_keys.dig('ticket', 'owner', 'discord_uid')).to eq('123456789012345678')
    end

    it 'does not carry the distribution memberships of the owner' do
      expect(payload['owner']).not_to have_key('ticket_distribution_member_ids')
    end
  end
end
