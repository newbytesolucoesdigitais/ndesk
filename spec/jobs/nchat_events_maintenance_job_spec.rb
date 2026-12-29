# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe NchatEventsMaintenanceJob, type: :job do
  let(:integration) { true }

  before { Setting.set('nchat_integration', integration) }

  describe 'stalled events' do
    let!(:stalled) { create_list(:nchat_event, 2, updated_at: 11.minutes.ago) }

    before do
      create(:nchat_event, updated_at: 9.minutes.ago)
      create(:nchat_event, status: 'failed', updated_at: 11.minutes.ago)
    end

    it 'are enqueued again, in the order of arrival' do
      described_class.perform_now

      expect(enqueued_jobs.map { [it['job_class'], it['arguments']] }).to eq(stalled.map { ['NchatEventJob', [it.id]] })
    end

    context 'with the integration turned off' do
      let(:integration) { false }

      it 'wait' do
        expect { described_class.perform_now }.not_to have_enqueued_job(NchatEventJob)
      end
    end

    it 'wait if another process turned the integration off' do
      switch_nchat_off_elsewhere

      expect { described_class.perform_now }.not_to have_enqueued_job(NchatEventJob)
    end
  end

  describe 'expired events' do
    def create_events(statuses, updated_at)
      statuses.map { |status| create(:nchat_event, status:, updated_at:) }
    end

    [true, false].each do |state|
      context "with the integration set to #{state}" do
        let(:integration) { state }

        it 'are removed after 90 days', :aggregate_failures do
          expired = create_events(%w[applied ignored rejected], 91.days.ago)
          recent  = create_events(%w[applied ignored rejected], 89.days.ago)

          described_class.perform_now

          expect(Nchat::Event.where(id: expired)).to be_empty
          expect(Nchat::Event.where(id: recent)).to match_array(recent)
        end
      end
    end

    it 'are not those without a resolution' do
      unresolved = create_events(%w[pending review failed], 200.days.ago)

      expect { described_class.perform_now }.not_to change { Nchat::Event.where(id: unresolved).count }.from(3)
    end

    it 'are told by their last change, not by their arrival' do
      event = create(:nchat_event, status: 'ignored', created_at: 200.days.ago, updated_at: 1.day.ago)

      described_class.perform_now

      expect(Nchat::Event).to exist(event.id)
    end
  end
end
