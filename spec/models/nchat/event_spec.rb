# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Nchat::Event do
  describe '#person?' do
    it 'is true only for the events of a person', :aggregate_failures do
      expect(build(:nchat_event, kind: 'account_user_created')).to be_person
      expect(build(:nchat_event, kind: 'account_user_deleted')).to be_person
      expect(build(:nchat_event, :account, kind: 'account_created')).not_to be_person
      expect(build(:nchat_event, :account, kind: 'account_deleted')).not_to be_person
    end
  end

  describe 'required data' do
    (described_class::STATUSES - ['rejected']).each do |status|
      it "needs the account ID, and the email address of a person, if #{status}", :aggregate_failures do
        expect(build(:nchat_event, status:)).to be_valid
        expect(build(:nchat_event, status:, account_id: nil)).not_to be_valid
        expect(build(:nchat_event, status:, email: nil)).not_to be_valid
        expect(build(:nchat_event, status:, email: ' ')).not_to be_valid

        expect(build(:nchat_event, :account, status:)).to be_valid
        expect(build(:nchat_event, :account, status:, account_id: nil)).not_to be_valid
      end
    end

    it 'may be missing in a rejected event', :aggregate_failures do
      expect(build(:nchat_event, status: 'rejected', account_id: nil, email: nil)).to be_valid
      expect(build(:nchat_event, :account, status: 'rejected', account_id: nil)).to be_valid
    end
  end

  describe '#superseded?' do
    def event(kind, **attributes)
      traits = described_class::PERSON_KINDS.include?(kind) ? [] : [:account]

      create(:nchat_event, *traits, kind:, **attributes)
    end

    shared_examples 'superseded by a newer event' do |kind, newer_kinds, superseding:, ignoring:|
      newer_kinds.each do |newer_kind|
        superseding.each do |status|
          it "is true for a newer #{newer_kind} which is #{status}" do
            older = event(kind)
            event(newer_kind, status:)

            expect(older).to be_superseded
          end
        end

        ignoring.each do |status|
          it "is false for a newer #{newer_kind} which is #{status}" do
            older = event(kind)
            event(newer_kind, status:)

            expect(older).not_to be_superseded
          end
        end
      end
    end

    context 'with account_user_created' do
      it_behaves_like 'superseded by a newer event', 'account_user_created', %w[account_user_created account_user_deleted],
                      superseding: %w[applied review ignored], ignoring: %w[pending rejected failed]
    end

    context 'with account_user_deleted' do
      it_behaves_like 'superseded by a newer event', 'account_user_deleted', %w[account_user_created account_user_deleted],
                      superseding: %w[applied review], ignoring: %w[ignored pending rejected failed]
    end

    context 'with account_created' do
      it_behaves_like 'superseded by a newer event', 'account_created', %w[account_created account_deleted],
                      superseding: %w[applied review ignored], ignoring: %w[pending rejected failed]
    end

    context 'with account_deleted' do
      it_behaves_like 'superseded by a newer event', 'account_deleted', %w[account_created account_deleted],
                      superseding: [], ignoring: %w[applied review ignored pending rejected failed]
    end

    it 'is false for an older event' do
      event('account_user_created', status: 'applied')

      expect(event('account_user_created')).not_to be_superseded
    end

    it 'is false for a newer event of another account' do
      older = event('account_user_created')
      event('account_user_created', status: 'applied', account_id: 134)

      expect(older).not_to be_superseded
    end

    it 'is false for a newer event of another email' do
      older = event('account_user_created')
      event('account_user_created', status: 'applied', email: 'other@example.com')

      expect(older).not_to be_superseded
    end

    it 'is false for a newer account event when this one is of a person' do
      older = event('account_user_created')
      event('account_deleted', status: 'applied', email: older.email)

      expect(older).not_to be_superseded
    end

    it 'is false for a newer person event when this one is of the account' do
      older = event('account_created')
      # Without an email address, which is not valid, only the kind tells them apart.
      build(:nchat_event, kind: 'account_user_created', status: 'applied', email: nil).save!(validate: false)

      expect(older).not_to be_superseded
    end
  end

  describe '#stalled?' do
    it 'is true only for a pending event which did not change for more than 10 minutes', :aggregate_failures do
      expect(build(:nchat_event, updated_at: 11.minutes.ago)).to be_stalled
      expect(build(:nchat_event, updated_at: 9.minutes.ago)).not_to be_stalled
      expect(build(:nchat_event, status: 'failed', updated_at: 11.minutes.ago)).not_to be_stalled
    end
  end

  describe '.unresolved' do
    let!(:failed)  { create(:nchat_event, status: 'failed') }
    let!(:review)  { create(:nchat_event, status: 'review') }
    let!(:stalled) { create(:nchat_event, status: 'pending', updated_at: 11.minutes.ago) }

    before do
      create(:nchat_event, status: 'pending', updated_at: 9.minutes.ago)

      %w[applied ignored rejected].each { |status| create(:nchat_event, status:, updated_at: 11.minutes.ago) }
    end

    it 'returns the failed, the review and the stalled events' do
      expect(described_class.unresolved).to contain_exactly(failed, review, stalled)
    end

    it 'keeps the conditions of the relation it is called on' do
      other = create(:nchat_event, status: 'failed', account_id: 134)

      expect(described_class.where(account_id: 134).unresolved).to contain_exactly(other)
    end

    it 'returns only the old pending events as stalled' do
      expect(described_class.stalled).to contain_exactly(stalled)
    end
  end
end
