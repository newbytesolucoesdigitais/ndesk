# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::ResolveReview do
  let(:email)        { 'maria@example.com' }
  let(:organization) { create(:organization, idcaixa: '122') }
  let!(:admin)       { create(:admin) }
  let(:decision)     { 'deactivate' }
  let!(:user)        { create(:customer, email:, organization:) }
  let(:review) do
    create(:nchat_event, kind: 'account_user_deleted', email:).tap { Service::Nchat::ApplyEvent.execute(event: it) }.reload
  end

  def resolve(event: review, decision: self.decision)
    described_class.with_current_user(admin).execute(event:, decision:)
  end

  def snapshot
    %w[users organizations organizations_users roles_users nchat_memberships nchat_profiles].index_with do |table|
      ActiveRecord::Base.connection.select_rows("SELECT * FROM #{table}").sort_by(&:to_s)
    end
  end

  def expect_decided(status, reason)
    expect(review.reload).to have_attributes(status:, reason:, decided_by_id: admin.id, decided_at: be_within(1.second).of(Time.current))
  end

  shared_examples 'leaving everything as it is' do |reason|
    it 'ignores the event with the reason and records who decided', :aggregate_failures do
      expect { resolve }.not_to change { snapshot }
      expect_decided('ignored', reason)
    end
  end

  before do
    Setting.set('nchat_integration', true)
    review
  end

  it 'needs a current user' do
    expect { described_class.execute(event: review, decision:) }.to raise_error(RuntimeError, %r{Current user is required})
  end

  describe 'deactivate' do
    it 'deactivates the examined user as the one who decided', :aggregate_failures do
      resolve

      expect(user.reload).to have_attributes(active: false, updated_by_id: admin.id, email:, organization_id: organization.id)
      expect(user.nchat_profile).to have_attributes(deactivated_at: be_present, created_by_integration: false)
      expect_decided('applied', nil)
      expect(History.list('User', user.id)).to include(include('attribute' => 'active', 'value_to' => 'false', 'created_by_id' => admin.id))
    end

    it 'works while the integration is turned off', :aggregate_failures do
      Setting.set('nchat_integration', false)
      resolve

      expect(user.reload.active).to be(false)
      expect_decided('applied', nil)
    end

    it 'lets the person be reactivated when they come back to NChat', :aggregate_failures do
      resolve
      Service::Nchat::ApplyEvent.execute(event: create(:nchat_event, email:))

      expect(user.reload.active).to be(true)
    end

    context 'when the person has another organization now' do
      before { user.update!(organization_ids: [create(:organization, idcaixa: '134').id]) }

      include_examples 'leaving everything as it is', 'The person belongs to another organization now.'
    end

    context 'when the person became an agent' do
      before { user.update!(roles: Role.where(name: 'Agent')) }

      include_examples 'leaving everything as it is', 'Protected person (internal email, agent or admin).'
    end

    context 'when the user is already inactive' do
      before { user.update!(active: false) }

      include_examples 'leaving everything as it is', 'The user is already inactive.'
    end

    context 'when somebody else changes the user after it was loaded' do
      def change_after_loading(&)
        allow(review).to receive(:user).and_wrap_original do |original|
          original.call.tap { yield(User.find(it.id)) }
        end
        # The same object, so that the stub is still on it.
        allow(review).to receive(:reload).and_return(review)
      end

      {
        'the email address'        => [->(user) { user.update!(email: 'maria.new@example.com') }, 'The email address of this user has changed.'],
        'the primary organization' => [->(user) { user.update!(organization: Organization.create!(name: 'Other', created_by_id: 1, updated_by_id: 1)) }, 'The person belongs to another organization now.'],
        'active'                   => [->(user) { user.update!(active: false) }, 'The user is already inactive.'],
      }.each do |text, (change, reason)|
        it "checks #{text} on the locked row", :aggregate_failures do
          change_after_loading(&change)
          resolve

          expect_decided('ignored', reason)
          expect(user.reload.nchat_profile).to be_nil
        end
      end
    end

    context 'when the email address has another owner now' do
      let!(:other) do
        user.update!(email: 'maria.new@example.com')
        create(:customer, email:, organization: create(:organization))
      end

      it 'changes neither of the two', :aggregate_failures do
        expect { resolve }.not_to change { snapshot }
        expect_decided('ignored', 'The email address of this user has changed.')
        expect([user.reload, other.reload]).to all(be_active)
      end
    end

    # The order of the checks tells which reason is shown.
    context 'when several reasons apply' do
      before { user.update!(active: false, roles: Role.where(name: 'Agent'), organization_ids: [create(:organization).id]) }

      include_examples 'leaving everything as it is', 'Protected person (internal email, agent or admin).'

      context 'when the email address changed too' do
        before { user.update!(email: 'maria.new@example.com') }

        include_examples 'leaving everything as it is', 'The email address of this user has changed.'
      end
    end

    context 'when the user is inactive and has another organization' do
      before { user.update!(active: false, organization_ids: [create(:organization).id]) }

      include_examples 'leaving everything as it is', 'The user is already inactive.'
    end
  end

  describe 'keep' do
    let(:decision) { 'keep' }

    include_examples 'leaving everything as it is', 'Kept active by decision.'

    context 'when the integration is turned off' do
      before { Setting.set('nchat_integration', false) }

      include_examples 'leaving everything as it is', 'Kept active by decision.'
    end

    context 'when somebody deactivated the user before' do
      before { user.update!(active: false) }

      include_examples 'leaving everything as it is', 'The user is already inactive.'
    end
  end

  describe 'refused' do
    shared_examples 'refusing' do |message|
      it 'raises and changes nothing', :aggregate_failures do
        expect { resolve }
          .to raise_error(Exceptions::UnprocessableContent, message)
          .and(not_change { [snapshot, Nchat::Event.find(review.id).attributes] })
      end
    end

    ['delete', '', nil].each do |unknown|
      context "with the decision #{unknown.inspect}" do
        let(:decision) { unknown }

        include_examples 'refusing', 'Unknown decision.'
      end
    end

    (Nchat::Event::STATUSES - ['review']).each do |status|
      context "with an event which is #{status}" do
        before { review.update!(status:) }

        include_examples 'refusing', 'Only events to be reviewed can be decided.'
      end
    end

    it 'does not decide twice, even with the event loaded before the first decision', :aggregate_failures do
      stale = Nchat::Event.find(review.id)
      resolve(decision: 'keep')

      expect { resolve(event: stale) }.to raise_error(Exceptions::UnprocessableContent)
      expect(user.reload.active).to be(true)
      expect(review.reload.reason).to eq('Kept active by decision.')
    end
  end
end
