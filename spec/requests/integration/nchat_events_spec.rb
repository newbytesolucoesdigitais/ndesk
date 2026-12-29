# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe 'Integration NChat events', performs_jobs: true, type: :request do
  let(:base)         { '/api/v1/integration/nchat' }
  let(:email)        { 'maria@example.com' }
  let(:organization) { create(:organization, idcaixa: '122') }
  let(:admin)        { create(:admin, firstname: 'Ana', lastname: 'Admin') }
  let(:failed)       { create(:nchat_event, status: 'failed', attempts: 5, reason: 'Boom') }
  let(:user)         { create(:customer, email:, organization:) }
  let(:review) do
    user
    create(:nchat_event, kind: 'account_user_deleted', email:).tap { Service::Nchat::ApplyEvent.execute(event: it) }.reload
  end

  before { Setting.set('nchat_integration', true) }

  def overview
    get "#{base}/events", as: :json
  end

  def rows
    json_response['events']
  end

  describe 'permission' do
    {
      'the overview' => -> { overview },
      'the token'    => -> { post "#{base}/token", as: :json },
      'the retry'    => -> { post "#{base}/events/#{failed.id}/retry", as: :json },
      'the decision' => -> { post "#{base}/events/#{review.id}/resolve", params: { decision: 'deactivate' }, as: :json },
    }.each do |text, call|
      describe text do
        def state
          [Setting.find_by(name: 'nchat_token').state_current, Nchat::Event.reorder(:id).map(&:attributes), User.find(user.id).active]
        end

        before { [failed, review] }

        shared_examples 'forbidding it' do
          it 'answers 403 and changes nothing', :aggregate_failures do
            expect { instance_exec(&call) }.not_to change { state }
            expect(response).to have_http_status(:forbidden)
          end
        end

        context 'without login' do
          include_examples 'forbidding it'
        end

        context 'when logged in as agent', authenticated_as: :agent do
          let(:agent) { create(:agent) }

          include_examples 'forbidding it'
        end

        context 'when logged in as customer', authenticated_as: :customer do
          let(:customer) { create(:customer) }

          include_examples 'forbidding it'
        end

        context 'with the permission of all integrations', authenticated_as: :integrator do
          let(:integrator) { create(:user, roles: [create(:role, permission_names: ['admin.integration'])]) }

          it 'answers 200' do
            instance_exec(&call)

            expect(response).to have_http_status(:ok)
          end
        end
      end
    end
  end

  describe 'as admin', authenticated_as: :admin do
    describe 'overview' do
      it 'answers with the URL, the token, the counts and the events', :aggregate_failures do
        Setting.set('http_type', 'https')
        Setting.set('fqdn', 'ndesk.example.com')
        event = create(:nchat_event, status: 'ignored', reason: 'Kept active by decision.', decided_by: admin, decided_at: Time.current)
        overview

        expect(response).to have_http_status(:ok)
        expect(json_response).to eq(
          'url'    => 'https://ndesk.example.com/api/v1/integration/nchat',
          'token'  => Setting.get('nchat_token'),
          'counts' => { 'failed' => 0, 'review' => 0, 'stalled' => 0 },
          'events' => [{
            'id'         => event.id,
            'kind'       => 'account_user_created',
            'account_id' => 122,
            'email'      => 'person@example.com',
            'status'     => 'ignored',
            'reason'     => 'Kept active by decision.',
            'decided_by' => 'Ana Admin',
            'created_at' => event.created_at.as_json,
            'stalled'    => false,
          }],
        )
      end

      it 'answers with the stored token, even if the cache of the settings is older' do
        overview
        Setting.where(name: 'nchat_token').update_all(state_current: { value: 'replaced-elsewhere' })
        overview

        expect(json_response['token']).to eq('replaced-elsewhere')
      end

      it 'shows the old unresolved events behind many newer ones', :aggregate_failures do
        old     = create(:nchat_event, status: 'review', created_at: 200.days.ago, updated_at: 200.days.ago)
        stalled = create(:nchat_event, created_at: 11.minutes.ago, updated_at: 11.minutes.ago)
        create_list(:nchat_event, 60, status: 'applied')
        overview

        expect(rows.pluck('id').first(2)).to eq([old.id, stalled.id])
        expect(rows.size).to eq(52)
        expect(rows.pluck('stalled').first(3)).to eq([false, true, false])
        expect(json_response['counts']).to eq('failed' => 0, 'review' => 1, 'stalled' => 1)
      end

      it 'lists the other events from the last changed to the first changed', :aggregate_failures do
        older = create(:nchat_event, status: 'applied', created_at: 1.day.ago, updated_at: 2.days.ago)
        newer = create(:nchat_event, status: 'rejected', created_at: 2.days.ago, updated_at: 1.day.ago)
        fresh = create(:nchat_event)
        overview

        expect(rows.pluck('id')).to eq([fresh.id, newer.id, older.id])
        expect(json_response['counts']).to eq('failed' => 0, 'review' => 0, 'stalled' => 0)
      end

      it 'limits the unresolved events to the 200 oldest, and counts all of them', :aggregate_failures do
        events = Array.new(202) { |index| create(:nchat_event, status: 'failed', created_at: (300 - index).minutes.ago) }
        overview

        expect(rows.pluck('id')).to eq(events.first(200).map(&:id))
        expect(json_response['counts']).to include('failed' => 202)
      end

      it 'does not query the users one by one' do
        create_list(:nchat_event, 2, status: 'applied').each { it.update!(decided_by: create(:admin)) }

        queries = []
        counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].match?(%r{FROM "users" WHERE "users"\."id" (=|IN)}) && !payload[:cached] }
        overview
        queries.clear
        ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { Nchat::Overview.new(token: 'x').as_json }

        expect(queries.size).to eq(1)
      end
    end

    # Otherwise whoever clicked would not see what happened, and believe that it worked.
    describe 'an old event behind more than 50 newer ones' do
      before { create_list(:nchat_event, 55, status: 'applied', created_at: 1.day.ago, updated_at: 1.day.ago) }

      def age(event)
        event.update_columns(created_at: 21.days.ago, updated_at: 21.days.ago)
      end

      it 'is in the answer to its decision, even if nothing changed', :aggregate_failures do
        age(review)
        user.update!(email: 'maria.new@example.com')
        post "#{base}/events/#{review.id}/resolve", params: { decision: 'deactivate' }, as: :json

        expect(rows.find { it['id'] == review.id }).to include('status' => 'ignored', 'reason' => 'The email address of this user has changed.')
      end

      it 'is in the answer to its retry', :aggregate_failures do
        age(failed)
        post "#{base}/events/#{failed.id}/retry", as: :json

        expect(rows.find { it['id'] == failed.id }).to include('status' => 'pending', 'reason' => nil, 'stalled' => false)
      end
    end

    describe 'token' do
      let!(:old_token) { Setting.get('nchat_token') }

      it 'replaces the token and answers with the new one', :aggregate_failures do
        post "#{base}/token", as: :json

        expect(response).to have_http_status(:ok)
        expect(json_response['token']).to match(%r{\A\h{64}\z}).and eq(Setting.get('nchat_token'))
        expect(json_response['token']).not_to eq(old_token)
      end

      it 'no longer accepts the old token' do
        post "#{base}/token", as: :json
        post base, params: { event: 'account_created', id: 122 }, headers: { 'X-NChat-Token' => old_token }, as: :json

        expect(response).to have_http_status(:unauthorized)
      end

      it 'leaves neither the old nor the new token in the audit log or the HTTP log', :aggregate_failures do
        expect { post "#{base}/token", as: :json }.to change { AuditLog.where(auditable: Setting.find_by(name: 'nchat_token')).count }.by(1)

        stored = [AuditLog.all, HttpLog.all].flat_map { |records| records.map(&:attributes) }.to_s

        expect(stored.include?(old_token)).to be(false)
        expect(stored.include?(json_response['token'])).to be(false)
      end
    end

    describe 'retry' do
      it 'processes a failed event again', :aggregate_failures do
        expect { post "#{base}/events/#{failed.id}/retry", as: :json }.to have_enqueued_job(NchatEventJob).with(failed.id)

        expect(response).to have_http_status(:ok)
        expect(failed.reload).to have_attributes(status: 'pending', attempts: 0, reason: nil)
        expect(rows.first).to include('id' => failed.id, 'status' => 'pending')
      end

      it 'refuses an applied event', :aggregate_failures do
        event = create(:nchat_event, status: 'applied')
        post "#{base}/events/#{event.id}/retry", as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(json_response['error']).to eq('Only failed events can be processed again.')
        expect(event.reload.status).to eq('applied')
      end

      it 'answers 404 for an unknown event' do
        post "#{base}/events/0/retry", as: :json

        expect(response).to have_http_status(:not_found)
      end
    end

    describe 'resolve' do
      def resolve(decision, event = review)
        post "#{base}/events/#{event.id}/resolve", params: { decision: }, as: :json
      end

      it 'deactivates the user', :aggregate_failures do
        resolve('deactivate')

        expect(response).to have_http_status(:ok)
        expect(user.reload.active).to be(false)
        expect(user.nchat_profile.deactivated_at).to be_present
        expect(review.reload).to have_attributes(status: 'applied', decided_by_id: admin.id, decided_at: be_present)
        expect(rows.first).to include('id' => review.id, 'status' => 'applied', 'decided_by' => 'Ana Admin')
      end

      it 'keeps the user', :aggregate_failures do
        review

        expect { resolve('keep') }.not_to change { user.reload.attributes }
        expect(review.reload).to have_attributes(status: 'ignored', reason: 'Kept active by decision.', decided_by_id: admin.id)
      end

      it 'refuses an unknown decision', :aggregate_failures do
        resolve('delete')

        expect(response).to have_http_status(:unprocessable_content)
        expect(json_response['error']).to eq('Unknown decision.')
        expect(review.reload.status).to eq('review')
      end

      it 'refuses an event which was already decided', :aggregate_failures do
        resolve('keep')
        resolve('deactivate')

        expect(response).to have_http_status(:unprocessable_content)
        expect(json_response['error']).to eq('Only events to be reviewed can be decided.')
        expect(user.reload.active).to be(true)
      end

      it 'answers 404 for an unknown event' do
        post "#{base}/events/0/resolve", params: { decision: 'keep' }, as: :json

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  # Zammad does not validate this without a screen. Protects against a change of upstream.
  describe 'a required custom attribute which is empty', authenticated_as: :admin, db_strategy: :reset do
    before do
      create(:object_manager_attribute_text, :required_screen, object_name: 'User', name: 'nchat_required', data_option_maxlength: 100)
        .tap { it.update!(data_option: it.data_option.merge('null' => false), screens: { 'edit' => { '-all-' => { 'shown' => true, 'required' => true } } }) }
      ObjectManager::Attribute.migration_execute
      User.reset_column_information
    end

    it 'does not stop the decision', :aggregate_failures do
      post "#{base}/events/#{review.id}/resolve", params: { decision: 'deactivate' }, as: :json

      expect(response).to have_http_status(:ok)
      expect(User.find(user.id)).to have_attributes(active: false, nchat_required: be_blank)
    end

    it 'does not stop the automatic removal', :aggregate_failures do
      create(:nchat_profile, user:, created_by_integration: true)
      event = create(:nchat_event, kind: 'account_user_deleted', email:)

      ApplicationHandleInfo.use('application_server') { Service::Nchat::ApplyEvent.execute(event:) }

      expect(event.reload.status).to eq('applied')
      expect(User.find(user.id)).to have_attributes(active: false, nchat_required: be_blank)
    end
  end
end
