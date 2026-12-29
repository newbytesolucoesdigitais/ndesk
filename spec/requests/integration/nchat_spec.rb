# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe 'Integration NChat', performs_jobs: true, type: :request do
  let(:url)     { '/api/v1/integration/nchat' }
  let(:token)   { Setting.get('nchat_token') }
  let(:headers) { { 'X-NChat-Token' => token } }
  let(:account) { { id: 122, name: 'Example Account' } }
  let(:person)  { { id: 7, name: 'Maria Example', email: 'maria@example.com', custom_attributes: { phone: '1' } } }
  let(:payload) { { event: 'account_user_created', account:, user: person, role: 'administrator' } }

  before { Setting.set('nchat_integration', true) }

  def send_event(body = payload, with: headers)
    post url, params: body, headers: with, as: :json
  end

  def send_raw(body, path: url, type: 'application/json')
    post path, params: body, headers: headers.merge('CONTENT_TYPE' => type)
  end

  shared_examples 'a refused request' do |status, message = nil|
    it "answers #{status} and stores nothing", :aggregate_failures do
      expect { perform }.not_to have_enqueued_job(NchatEventJob)
      expect(response).to have_http_status(status)
      expect(json_response['error']).to eq(message) if message
      expect(Nchat::Event.count).to eq(0)
    end
  end

  describe 'events' do
    {
      'account_created'      => { id: 122, name: 'Example Account', event: 'account_created', users: [{ id: 1, name: 'Admin', email: 'admin-of-account@example.com' }] },
      'account_deleted'      => { id: 122, name: 'Example Account', event: 'account_deleted' },
      'account_user_created' => { account: { id: 122, name: 'Example Account' }, user: { id: 7, name: 'Maria', email: 'maria@example.com', custom_attributes: {} }, role: 'agent', event: 'account_user_created' },
      'account_user_deleted' => { account: { id: 122, name: 'Example Account' }, user: { id: 7, name: 'Maria', email: 'maria@example.com' }, role: 'agent', event: 'account_user_deleted' },
    }.each do |kind, body|
      it "accepts #{kind}", :aggregate_failures do
        expect { send_event(body) }.to change(Nchat::Event, :count).by(1).and have_enqueued_job(NchatEventJob)
        expect(response).to have_http_status(:ok)
        expect(json_response).to eq('result' => 'accepted')
        expect(Nchat::Event.last).to have_attributes(kind:, status: 'pending', account_id: 122)
      end
    end

    it 'accepts a body of exactly 64 KB' do
      body = payload.to_json
      send_raw(body + (' ' * (64.kilobytes - body.bytesize)))

      expect(response).to have_http_status(:ok)
    end
  end

  describe 'token' do
    context 'without header' do
      let(:perform) { send_event(with: {}) }

      it_behaves_like 'a refused request', :unauthorized, 'The provided token is invalid.'
    end

    context 'with a wrong token' do
      let(:perform) { send_event(with: { 'X-NChat-Token' => 'wrong' }) }

      it_behaves_like 'a refused request', :unauthorized, 'The provided token is invalid.'
    end

    context 'with an empty header and an empty setting' do
      let(:perform) { send_event(with: { 'X-NChat-Token' => '' }) }

      before { Setting.set('nchat_token', '') }

      it_behaves_like 'a refused request', :unauthorized, 'The provided token is invalid.'
    end

    context 'with a wrong token and the integration switched off' do
      let(:perform) { send_event(with: { 'X-NChat-Token' => 'wrong' }) }

      before { Setting.set('nchat_integration', false) }

      it_behaves_like 'a refused request', :unauthorized, 'The provided token is invalid.'
    end

    context 'with a wrong token and a form body' do
      let(:perform) { post url, params: payload, headers: { 'X-NChat-Token' => 'wrong' } }

      it_behaves_like 'a refused request', :unauthorized, 'The provided token is invalid.'
    end

    context 'with a wrong token and a too large body' do
      let(:perform) { send_event(payload.merge(role: 'a' * 64.kilobytes), with: { 'X-NChat-Token' => 'wrong' }) }

      it_behaves_like 'a refused request', :unauthorized, 'The provided token is invalid.'
    end

    it 'does not answer with the token', :aggregate_failures do
      send_event(with: { 'X-NChat-Token' => 'wrong' })

      expect(response.body.include?(token)).to be(false)
      expect(response.headers.to_h.to_s.include?(token)).to be(false)
    end

    it 'refuses a replaced token at once', :aggregate_failures do
      old_token = Setting.get('nchat_token')
      new_token = SecureRandom.hex(32)
      # Behind the back of the model, so that the cache of the settings stays.
      Setting.where(name: 'nchat_token').update_all(state_current: { value: new_token })

      send_event(with: { 'X-NChat-Token' => old_token })
      expect(response).to have_http_status(:unauthorized)

      send_event(with: { 'X-NChat-Token' => new_token })
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'integration switched off' do
    before { Setting.set('nchat_integration', false) }

    context 'with a JSON body' do
      let(:perform) { send_event }

      it_behaves_like 'a refused request', :unprocessable_content, 'Feature is disabled, please contact your administrator!'
    end

    context 'with a form body' do
      let(:perform) { post url, params: payload, headers: }

      it_behaves_like 'a refused request', :unprocessable_content, 'Feature is disabled, please contact your administrator!'
    end
  end

  describe 'integration switched off by another process' do
    let(:perform) { send_event }

    before { switch_nchat_off_elsewhere }

    it_behaves_like 'a refused request', :unprocessable_content, 'Feature is disabled, please contact your administrator!'
  end

  describe 'body' do
    context 'with more than 64 KB' do
      let(:perform) do
        body = payload.to_json
        send_raw(body + (' ' * (64.kilobytes - body.bytesize + 1)))
      end

      it_behaves_like 'a refused request', :unprocessable_content, 'The request body is too large.'
    end

    context 'with malformed JSON' do
      let(:perform) { send_raw('{"event":') }

      it_behaves_like 'a refused request', :bad_request
    end

    context 'when it is sent as a form' do
      let(:perform) { post url, params: payload, headers: }

      it_behaves_like 'a refused request', :unprocessable_content, 'The request body must be JSON.'
    end

    context 'when it is sent as text' do
      let(:perform) { send_raw(payload.to_json, type: 'text/plain') }

      it_behaves_like 'a refused request', :unprocessable_content, 'The request body must be JSON.'
    end

    context 'with the event only in the query string' do
      let(:perform) { send_raw({ id: 122 }.to_json, path: "#{url}?event=account_created") }

      it_behaves_like 'a refused request', :unprocessable_content, 'Unknown event.'
    end

    context 'when it is a list' do
      let(:perform) { send_event([payload]) }

      it_behaves_like 'a refused request', :unprocessable_content, 'Unknown event.'
    end

    context 'with another event' do
      let(:perform) { send_event(payload.merge(event: 'conversation_created')) }

      it_behaves_like 'a refused request', :unprocessable_content, 'Unknown event.'
    end

    context 'when everything is inside of "body"' do
      let(:perform) { send_event({ body: payload }) }

      it_behaves_like 'a refused request', :unprocessable_content, 'Unknown event.'
    end

    it 'takes the fields from the body, not from the query string' do
      send_raw({ event: 'account_created' }.to_json, path: "#{url}?id=122")

      expect(Nchat::Event.last).to have_attributes(status: 'rejected', account_id: nil)
    end
  end

  describe 'rejected events' do
    shared_examples 'a rejected event' do |reason|
      it 'answers 422 and stores it as rejected', :aggregate_failures do
        expect { send_event(body) }.to change(Nchat::Event, :count).by(1)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json_response['error']).to eq(reason)
        expect(Nchat::Event.last.status).to eq('rejected')
        expect(NchatEventJob).not_to have_been_enqueued
      end
    end

    context 'without email address' do
      let(:body) { payload.merge(user: person.except(:email)) }

      it_behaves_like 'a rejected event', 'The email address is missing or invalid.'
    end

    [nil, '', '   ', 'x', { address: 'maria@example.com' }].each do |email|
      context "with the email address #{email.inspect}" do
        let(:body) { payload.merge(user: person.merge(email:)) }

        it_behaves_like 'a rejected event', 'The email address is missing or invalid.'
      end
    end

    context 'without account ID' do
      let(:body) { payload.merge(account: account.except(:id)) }

      it_behaves_like 'a rejected event', 'The account ID is missing or invalid.'
    end

    [0, -1, 'abc', 2_147_483_648].each do |id|
      context "with the account ID #{id.inspect}" do
        let(:body) { payload.merge(account: account.merge(id:)) }

        it_behaves_like 'a rejected event', 'The account ID is missing or invalid.'
      end
    end
  end

  describe 'traces' do
    let(:body) { { event: 'account_created', id: 122, name: 'Example Account', users: [{ email: 'admin-of-account@example.com' }] } }

    it 'keeps neither the token nor the users', :aggregate_failures do
      send_event(body)

      stored = [HttpLog.all, Nchat::Event.all].flat_map { |records| records.map(&:attributes) }.to_s

      expect(Nchat::Event.count).to eq(1)
      expect(stored.include?(token)).to be(false)
      expect(stored).not_to include('admin-of-account')
    end
  end

  describe 'session' do
    around do |example|
      forgery_protection = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = forgery_protection
    end

    it 'needs none and starts none', :aggregate_failures do
      expect { send_event }.not_to change(Session, :count)
      expect(response).to have_http_status(:ok)
      expect(response.headers['CSRF-TOKEN']).to be_nil
      expect(response.headers['Set-Cookie']).to be_blank
    end

    it 'starts none for a wrong token', :aggregate_failures do
      expect { send_event(with: { 'X-NChat-Token' => 'wrong' }) }.not_to change(Session, :count)
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers['CSRF-TOKEN']).to be_nil
      expect(response.headers['Set-Cookie']).to be_blank
    end
  end

  it 'leaves the event to the maintenance if the queue fails', :aggregate_failures do
    allow(NchatEventJob).to receive(:perform_later).and_raise('Boom')
    send_event

    expect(response).to have_http_status(:ok)
    event = Nchat::Event.last
    expect(event.status).to eq('pending')

    allow(NchatEventJob).to receive(:perform_later).and_call_original
    travel 11.minutes
    perform_enqueued_jobs { NchatEventsMaintenanceJob.perform_now }

    expect(event.reload.status).to eq('applied')
  end
end
