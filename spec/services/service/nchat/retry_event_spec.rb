# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::RetryEvent, performs_jobs: true do
  subject(:retry_event) { described_class.execute(event:) }

  let(:event) { create(:nchat_event, status: 'failed', attempts: 5, reason: 'Boom') }

  it 'puts the event back to pending and enqueues the job', :aggregate_failures do
    expect { retry_event }.to have_enqueued_job(NchatEventJob).with(event.id).once
    expect(event.reload).to have_attributes(status: 'pending', attempts: 0, reason: nil, decided_by_id: nil, decided_at: nil)
  end

  it 'does not apply the event itself' do
    allow(Service::Nchat::ApplyEvent).to receive(:execute)
    retry_event

    expect(Service::Nchat::ApplyEvent).not_to have_received(:execute)
  end

  it 'enqueues the job after the change is written' do
    status_at_enqueue = nil
    allow(NchatEventJob).to receive(:perform_later) { status_at_enqueue = Nchat::Event.find(event.id).status }
    retry_event

    expect(status_at_enqueue).to eq('pending')
  end

  # NchatEventsMaintenanceJob enqueues it again.
  it 'leaves the event pending and logs the error if the queue fails', :aggregate_failures do
    allow(NchatEventJob).to receive(:perform_later).and_raise('Boom')
    allow(Rails.logger).to receive(:error)

    expect { retry_event }.not_to raise_error
    expect(event.reload.status).to eq('pending')
    expect(Rails.logger).to have_received(:error).with(have_attributes(message: 'Boom'))
  end

  (Nchat::Event::STATUSES - ['failed']).each do |status|
    context "with an event which is #{status}" do
      let(:event) { create(:nchat_event, status:, attempts: 1, reason: 'As before') }

      it 'refuses it and changes nothing', :aggregate_failures do
        event

        expect { retry_event }
          .to raise_error(Exceptions::UnprocessableContent, 'Only failed events can be processed again.')
          .and not_change { Nchat::Event.find(event.id).attributes }
        expect(NchatEventJob).not_to have_been_enqueued
      end
    end
  end

  it 'reads the status again, as it may have changed since the event was loaded', :aggregate_failures do
    Nchat::Event.find(event.id).update!(status: 'applied')

    expect { retry_event }.to raise_error(Exceptions::UnprocessableContent)
    expect(Nchat::Event.find(event.id).status).to eq('applied')
    expect(NchatEventJob).not_to have_been_enqueued
  end
end
