# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe User::NchatAccount do
  let(:user) { create(:customer) }

  describe 'deactivation mark' do
    let(:user)     { create(:customer, active: false) }
    let!(:profile) { create(:nchat_profile, user:, deactivated_at: 1.day.ago) }

    it 'is released when somebody else changes active' do
      user.update!(active: true)

      expect(profile.reload.deactivated_at).to be_nil
    end

    it 'is released when another object set it after the profile was loaded' do
      profile.update!(deactivated_at: nil)
      user.nchat_profile
      Nchat::Profile.find(profile.id).update!(deactivated_at: 1.day.ago)

      user.update!(active: true)

      expect(profile.reload.deactivated_at).to be_nil
    end

    it 'is kept when the integration changes active' do
      user.nchat_sync = true
      user.update!(active: true)

      expect(profile.reload.deactivated_at).to be_present
    end

    it 'is kept when active does not change' do
      user.update!(firstname: 'Renamed')

      expect(profile.reload.deactivated_at).to be_present
    end
  end

  describe '#nchat_deactivate!' do
    it 'deactivates the user with a mark which #nchat_reactivate! takes back', :aggregate_failures do
      user.nchat_deactivate!

      expect(user.reload).to have_attributes(active: false, nchat_deactivated?: true)

      user.nchat_reactivate!

      expect(user.reload).to have_attributes(active: true, nchat_deactivated?: false)
      expect(user.nchat_profile.deactivated_at).to be_nil
    end

    it 'leaves no mark on a user who is already inactive' do
      user.update!(active: false)

      expect { user.nchat_deactivate! }.not_to change { [user.reload.attributes, user.nchat_profile] }
    end

    it 'leaves no mark if the user cannot be saved', :aggregate_failures do
      user.email = 'invalid'

      expect { user.nchat_deactivate! }.to raise_error(ActiveRecord::RecordInvalid)
      expect(User.find(user.id)).to have_attributes(active: true, nchat_profile: nil)
      expect(user.nchat_sync).to be(false)
    end
  end

  describe 'merge of two users' do
    # Agents, as only they can have mentions, which are moved first.
    let(:user)         { create(:agent, groups: Group.all) }
    let(:duplicate)    { create(:agent, groups: Group.all) }
    let(:organization) { create(:organization) }
    let(:ticket)       { create(:ticket, group: Group.first, customer: duplicate) }
    let!(:mention)     { create(:mention, mentionable: ticket, user: duplicate) }
    let!(:taskbar)     { create(:taskbar, user_id: duplicate.id) }

    shared_examples 'refusing the merge' do
      def state
        models = [Mention, Taskbar, Nchat::Profile, Nchat::Membership, Nchat::Event]

        [ticket.reload, *models.flat_map { it.reorder(:id).to_a }].map(&:attributes)
      end

      before { create(:nchat_event, user: duplicate) }

      it 'raises before anything is moved', :aggregate_failures do
        expect { user.merge(duplicate.id) }
          .to raise_error(Exceptions::UnprocessableContent, 'These users cannot be merged, because both have an NChat profile or an NChat membership in the same organization.')
          .and(not_change { state })
      end
    end

    context 'when both have a profile' do
      before { [user, duplicate].each { create(:nchat_profile, user: it) } }

      include_examples 'refusing the merge'
    end

    context 'when both have a membership of the same organization' do
      before { { user => 'active', duplicate => 'left' }.each { |user, state| create(:nchat_membership, user:, organization:, state:) } }

      include_examples 'refusing the merge'
    end

    context 'when no record of one stands in the way of the other' do
      let!(:profile)     { create(:nchat_profile, user:, created_by_integration: true) }
      let!(:memberships) { [user, duplicate].map { create(:nchat_membership, user: it) } }
      let!(:own_event)   { create(:nchat_event, user: duplicate) }
      let!(:decided)     { create(:nchat_event, decided_by: duplicate) }

      # The membership of a third person does not count.
      before { create(:nchat_membership, organization: memberships.last.organization) }

      it 'moves them with the other references', :aggregate_failures do
        expect(user.merge(duplicate.id)).to be(true)

        expect([mention, taskbar, profile, own_event, *memberships].map { it.reload.user_id }).to all(eq(user.id))
        expect(decided.reload.decided_by_id).to eq(user.id)
        expect(ticket.reload.customer_id).to eq(user.id)
      end
    end

    context 'when only the duplicate has a profile' do
      before { create(:nchat_profile, user: duplicate, created_by_integration: true, deactivated_at: 1.day.ago) }

      it 'does not take over how the duplicate was created, nor who deactivated it', :aggregate_failures do
        expect(user.merge(duplicate.id)).to be(true)

        expect(Nchat::Profile.where(user_id: [user.id, duplicate.id])).to be_empty
        expect(User.find(user.id)).to have_attributes(active: true, nchat_profile: nil)
      end
    end
  end

  describe 'removal of the user' do
    let!(:profile)    { create(:nchat_profile, user:) }
    let!(:membership) { create(:nchat_membership, user:) }
    let!(:own_event)  { create(:nchat_event, user:) }
    let!(:decided)    { create(:nchat_event, decided_by: user, decided_at: Time.current) }

    it 'removes the profile, the memberships and the events of the user', :aggregate_failures do
      user.destroy!

      expect(Nchat::Profile).not_to exist(profile.id)
      expect(Nchat::Membership).not_to exist(membership.id)
      expect(Nchat::Event).not_to exist(own_event.id)
    end

    it 'keeps the events decided by the user, without the decider' do
      user.destroy!

      expect(decided.reload.decided_by_id).to be_nil
    end
  end

  describe 'removal of the organization' do
    let!(:membership) { create(:nchat_membership) }

    it 'removes its memberships' do
      membership.organization.destroy

      expect(Nchat::Membership).not_to exist(membership.id)
    end
  end

  describe 'API attributes' do
    let!(:membership) { create(:nchat_membership, user:) }

    before do
      create(:nchat_profile, user:)
      create(:nchat_event, user:, decided_by: user)
    end

    it 'does not add the integration records to the user', :aggregate_failures do
      expect(user.reload.nchat_memberships).to contain_exactly(membership)
      expect(user.attributes_with_association_ids.keys.grep(%r{\Anchat})).to be_empty
    end

    it 'does not add the integration records to the organization', :aggregate_failures do
      organization = membership.organization.reload

      expect(organization.nchat_memberships).to contain_exactly(membership)
      expect(organization.attributes_with_association_ids.keys.grep(%r{\Anchat})).to be_empty
    end
  end
end
