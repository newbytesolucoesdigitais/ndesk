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
