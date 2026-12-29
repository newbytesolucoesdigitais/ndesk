# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe NchatEventJob, type: :job do
  let(:email) { 'maria@example.com' }
  let(:event) { create(:nchat_event, email:) }

  before { Setting.set('nchat_integration', true) }

  def perform
    described_class.perform_now(event.id)
  end

  it 'applies the event' do
    perform

    expect(event.reload).to have_attributes(status: 'applied', attempts: 0, user: have_attributes(email:))
  end

  it 'does nothing if the event does not exist anymore', :aggregate_failures do
    event.destroy!
    allow(Rails.logger).to receive(:error)

    expect { perform }.not_to raise_error
    expect(Rails.logger).not_to have_received(:error)
  end

  describe 'errors' do
    def fail_with(...)
      allow(Service::Nchat::PersonAdded).to receive(:execute).and_raise(...)
    end

    it 'are tried again after 30, 60, 90 and 120 seconds, and the fifth one is final', :aggregate_failures do
      freeze_time
      fail_with('Boom')

      [30, 60, 90, 120].each.with_index(1) do |seconds, attempts|
        expect { perform }.to have_enqueued_job(described_class).with(event.id).at(seconds.seconds.from_now).exactly(:once)
        expect(event.reload).to have_attributes(status: 'pending', reason: nil, attempts:)
      end

      expect { perform }.not_to have_enqueued_job
      expect(event.reload).to have_attributes(status: 'failed', reason: 'Boom', attempts: 5)
    end

    it 'are logged' do
      allow(Rails.logger).to receive(:error)
      fail_with('Boom')
      perform

      expect(Rails.logger).to have_received(:error).with(have_attributes(message: 'Boom'))
    end

    it 'are final at once if another attempt cannot help', :aggregate_failures do
      Setting.set('user_email_multiple_use', true)
      create_list(:customer, 2, email:)

      expect { perform }.not_to have_enqueued_job(described_class)
      expect(event.reload).to have_attributes(status: 'failed', reason: 'More than one user has this email address.', attempts: 1)
    end

    context 'when the account ID does not fit into its column' do
      include_context 'with a limited idcaixa column', 2

      it 'are final at once, with nothing else stored', :aggregate_failures do
        create(:organization, idcaixa: '12')
        events = [event, create(:nchat_event, :account)]

        expect { events.each { described_class.perform_now(it.id) } }.not_to change { [User, Organization, Nchat::Membership].map(&:count) }
        expect(events.each(&:reload)).to all(have_attributes(status: 'failed', reason: 'The organization field idcaixa cannot hold this account ID.', user_id: nil))
      end
    end

    it 'keep up to 500 characters as the reason' do
      fail_with(Nchat::UnresolvableError, 'x' * 501)
      perform

      expect(event.reload.reason).to eq('x' * 500)
    end

    it 'leave no user behind if they come after its creation', :aggregate_failures do
      event
      allow_any_instance_of(Nchat::Membership).to receive(:update!).and_raise('Boom')

      expect { perform }.not_to change(User, :count)
      expect(event.reload).to have_attributes(status: 'pending', attempts: 1, user_id: nil)
    end

    # PostgreSQL then refuses every other statement until the rollback.
    it 'of the database are recorded too, with nothing else stored', :aggregate_failures do
      event
      allow(Rails.logger).to receive(:error)
      allow_any_instance_of(Nchat::Membership).to receive(:update!).and_wrap_original do |original, **attributes|
        original.call(**attributes, started_at: nil)
      end

      expect { perform }
        .to have_enqueued_job(described_class).with(event.id).once
        .and(not_change { [User, Organization, Nchat::Profile, Nchat::Membership].map(&:count) })
      expect(event.reload).to have_attributes(status: 'pending', reason: nil, attempts: 1, user_id: nil)
      expect(Rails.logger).to have_received(:error).with(instance_of(ActiveRecord::NotNullViolation)).once
    end

    it 'do not touch an event which another job applied in the meantime', :aggregate_failures do
      allow(Service::Nchat::ApplyEvent).to receive(:execute) do
        Nchat::Event.find(event.id).update!(status: 'applied')
        raise 'Late'
      end

      expect { perform }.not_to have_enqueued_job(described_class)
      expect(event.reload).to have_attributes(status: 'applied', reason: nil, attempts: 0)
    end

    it 'do not fail the job if the event was removed in the meantime' do
      allow(Service::Nchat::ApplyEvent).to receive(:execute) do
        event.destroy!
        raise 'Late'
      end

      expect { perform }.not_to raise_error
    end

    it 'count per event if two jobs apply the same one', :aggregate_failures, performs_jobs: true do
      fail_with('Boom')

      2.times { described_class.perform_later(event.id) }
      perform_enqueued_jobs while enqueued_jobs.any?

      expect(Service::Nchat::PersonAdded).to have_received(:execute).exactly(5).times
      expect(event.reload).to have_attributes(status: 'failed', reason: 'Boom', attempts: 5)
    end
  end

  it 'does not even wait for the lock if another process turned the integration off', :aggregate_failures do
    event
    switch_nchat_off_elsewhere
    allow(Nchat::Lock).to receive(:synchronize)
    perform

    expect(Nchat::Lock).not_to have_received(:synchronize)
    expect(event.reload).to have_attributes(status: 'pending', attempts: 0)
  end

  context 'when the integration is turned off after the event arrived', performs_jobs: true do
    before do
      Setting.set('nchat_integration', false)
      described_class.perform_later(event.id)
      perform_enqueued_jobs
    end

    it 'waits, and the maintenance applies the event once it is on again', :aggregate_failures do
      expect(event.reload).to have_attributes(status: 'pending', attempts: 0)

      travel 11.minutes
      Setting.set('nchat_integration', true)
      NchatEventsMaintenanceJob.perform_now
      perform_enqueued_jobs

      expect(event.reload.status).to eq('applied')
    end
  end
end
