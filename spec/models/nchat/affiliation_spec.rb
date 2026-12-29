# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Nchat::Affiliation do
  subject(:affiliation) { described_class.new(user) }

  let(:user)           { create(:customer, organization: primary, organizations: secondaries) }
  let(:primary)        { organization_a }
  let(:secondaries)    { [] }
  let(:organization_a) { create(:organization) }
  let(:organization_b) { create(:organization) }
  let(:organization_c) { create(:organization) }

  def membership(organization)
    Nchat::Membership.find_by(user:, organization:)
  end

  describe '#current_organization_ids' do
    let(:secondaries) { [organization_b, organization_c] }

    it 'returns the primary and the secondary organizations without the ended ones' do
      create(:nchat_membership, user:, organization: organization_a)
      create(:nchat_membership, user:, organization: organization_b, state: 'ended')

      expect(affiliation.current_organization_ids).to contain_exactly(organization_a.id, organization_c.id)
    end

    it 'returns an organization which was left and added again by hand' do
      affiliation.leave!(organization_b)
      user.update!(organizations: [organization_b, organization_c])

      expect(affiliation.current_organization_ids).to include(organization_b.id)
    end
  end

  describe '#join!' do
    context 'when the user has no organization' do
      let(:primary) { nil }

      it 'makes it the primary organization', :aggregate_failures do
        affiliation.join!(organization_a)

        expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [])
        expect(membership(organization_a)).to have_attributes(state: 'active', ended_at: nil)
      end
    end

    it 'adds it as a secondary organization when there is a primary one' do
      affiliation.join!(organization_b)

      expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [organization_b.id])
    end

    it 'changes nothing when repeated', :aggregate_failures do
      affiliation.join!(organization_b)

      travel 1.day

      expect { affiliation.join!(organization_b) }
        .to not_change { membership(organization_b).attributes }
        .and not_change(Nchat::Membership, :count)
      expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [organization_b.id])
    end

    context 'when the primary organization is ended' do
      before { affiliation.finish!(organization_a) }

      it 'replaces it', :aggregate_failures do
        affiliation.join!(organization_b)

        expect(user.reload).to have_attributes(organization_id: organization_b.id, organization_ids: [])
        expect(membership(organization_a)).to have_attributes(state: 'left', ended_at: be_present)
      end

      it 'activates it again when the user is back', :aggregate_failures do
        travel 1.day

        affiliation.join!(organization_a)

        expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [])
        expect(membership(organization_a)).to have_attributes(state: 'active', ended_at: nil, started_at: be_within(1.minute).of(Time.current))
      end

      context 'with another organization added by hand' do
        # Older than the one added by hand, which would win if the lowest ID decided.
        let!(:joined) { create(:organization) }

        before { user.update!(organizations: [organization_c]) }

        it 'adds the new one as a secondary organization' do
          affiliation.join!(joined)

          expect(user.reload).to have_attributes(organization_id: organization_c.id, organization_ids: [joined.id])
        end

        it 'keeps the primary organization when the user is back in it' do
          affiliation.join!(organization_a)

          expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [organization_c.id])
        end
      end

      context 'with two other organizations on the user' do
        let(:secondaries) { [organization_b, organization_c] }
        let(:lowest)      { secondaries.min_by(&:id) }
        let(:highest)     { secondaries.max_by(&:id) }

        def expect_replaced(primary:, secondary:)
          expect(user.reload).to have_attributes(organization_id: primary.id, organization_ids: [secondary.id])
          expect(membership(organization_a).state).to eq('left')
        end

        it 'promotes the lowest ID when there were no memberships, whichever is joined', :aggregate_failures do
          affiliation.join!(highest)

          expect_replaced(primary: lowest, secondary: highest)
        end

        it 'promotes the joined one if it has the lowest ID', :aggregate_failures do
          affiliation.join!(lowest)

          expect_replaced(primary: lowest, secondary: highest)
        end

        it 'promotes the one with the only active membership, even if the other one is joined', :aggregate_failures do
          create(:nchat_membership, user:, organization: highest)

          affiliation.join!(lowest)

          expect_replaced(primary: highest, secondary: lowest)
        end

        it 'promotes the joined one if it already had the oldest active membership', :aggregate_failures do
          create(:nchat_membership, user:, organization: lowest, started_at: 1.day.ago)
          create(:nchat_membership, user:, organization: highest, started_at: 2.days.ago)

          affiliation.join!(highest)

          expect_replaced(primary: highest, secondary: lowest)
        end

        it 'does not promote the joined one if it was ended before', :aggregate_failures do
          affiliation.finish!(lowest)

          affiliation.join!(lowest)

          expect_replaced(primary: highest, secondary: lowest)
        end

        it 'keeps the primary organization when the user is back in it, even if another ended one goes', :aggregate_failures do
          affiliation.finish!(lowest)

          affiliation.join!(organization_a)

          expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [highest.id])
          expect([organization_a, lowest].map { membership(it).state }).to eq(%w[active left])
        end

        it 'promotes the joined one if all of them were ended before', :aggregate_failures do
          secondaries.each { affiliation.finish!(it) }

          affiliation.join!(highest)

          expect(user.reload).to have_attributes(organization_id: highest.id, organization_ids: [])
          expect([organization_a, lowest].map { membership(it).state }).to all(eq('left'))
        end
      end
    end

    context 'when the primary organization is current and two others have older memberships' do
      let(:secondaries) { [organization_b, organization_c] }

      before { secondaries.each { create(:nchat_membership, user:, organization: it, started_at: 1.day.ago) } }

      it 'keeps it, whichever is joined', :aggregate_failures do
        [organization_a, organization_b, create(:organization)].each do |organization|
          affiliation.join!(organization)

          expect(user.reload.organization_id).to eq(organization_a.id)
        end
      end
    end

    it 'activates an organization which was left', :aggregate_failures do
      affiliation.join!(organization_b)
      affiliation.leave!(organization_b)

      travel 1.day

      affiliation.join!(organization_b)

      expect(user.reload.organization_ids).to eq([organization_b.id])
      expect(membership(organization_b)).to have_attributes(state: 'active', ended_at: nil, started_at: be_within(1.minute).of(Time.current))
    end
  end

  describe '#leave!' do
    let(:secondaries) { [organization_b, organization_c] }

    it 'keeps the primary organization when a secondary one is left', :aggregate_failures do
      affiliation.leave!(organization_b)

      expect(user.reload).to have_attributes(organization_id: organization_a.id, organization_ids: [organization_c.id])
      expect(membership(organization_b)).to have_attributes(state: 'left', ended_at: be_present)
    end

    it 'promotes the oldest active membership when the primary one is left' do
      create(:nchat_membership, user:, organization: organization_b, started_at: 1.day.ago)
      create(:nchat_membership, user:, organization: organization_c, started_at: 2.days.ago)

      affiliation.leave!(organization_a)

      expect(user.reload).to have_attributes(organization_id: organization_c.id, organization_ids: [organization_b.id])
    end

    it 'promotes the lowest ID when there are no memberships' do
      lowest, highest = [organization_b, organization_c].sort_by(&:id)

      affiliation.leave!(organization_a)

      expect(user.reload).to have_attributes(organization_id: lowest.id, organization_ids: [highest.id])
    end

    it 'does not promote an ended organization while there is another one' do
      lowest, highest = [organization_b, organization_c].sort_by(&:id)
      affiliation.finish!(lowest)

      affiliation.leave!(organization_a)

      expect(user.reload).to have_attributes(organization_id: highest.id, organization_ids: [lowest.id])
    end

    context 'when it is the only organization' do
      let(:secondaries) { [] }

      it 'leaves the user without any' do
        affiliation.leave!(organization_a)

        expect(user.reload).to have_attributes(organization_id: nil, organization_ids: [])
      end
    end

    context 'when the user cannot be saved' do
      before do
        create(:nchat_membership, user:, organization: organization_a)

        user.skip_ticket_organization_update = :previous
        user.email = 'invalid'
      end

      it 'changes nothing', :aggregate_failures do
        expect { affiliation.leave!(organization_a) }.to raise_error(ActiveRecord::RecordInvalid)

        expect(User.find(user.id)).to have_attributes(organization_id: organization_a.id, organization_ids: contain_exactly(organization_b.id, organization_c.id))
        expect(membership(organization_a)).to have_attributes(state: 'active', ended_at: nil)
        expect(user.skip_ticket_organization_update).to eq(:previous)
      end
    end
  end

  describe '#finish!' do
    it 'keeps the organization on the user, but not as a current one', :aggregate_failures do
      affiliation.finish!(organization_a)

      expect(user.reload.organization_id).to eq(organization_a.id)
      expect(affiliation.current_organization_ids).to be_empty
      expect(membership(organization_a)).to have_attributes(state: 'ended', ended_at: be_present)
    end

    it 'does not count an organization which was already left as still on the user' do
      affiliation.leave!(organization_a)
      affiliation.finish!(organization_a)

      expect(membership(organization_a).state).to eq('left')
    end
  end

  describe 'update of the user' do
    let(:secondaries) { [organization_b] }

    before do
      affiliation.join!(organization_a)

      travel 1.day
    end

    it 'changes updated_at when a secondary organization is joined' do
      expect { affiliation.join!(organization_c) }.to change { user.reload.updated_at }
    end

    it 'changes updated_at when a secondary organization is left' do
      expect { affiliation.leave!(organization_b) }.to change { user.reload.updated_at }
    end

    it 'keeps updated_at when the organizations stay the same' do
      expect { affiliation.join!(organization_a) }.not_to change { user.reload.updated_at }
    end

    context 'with a search index', performs_jobs: true do
      before { allow(SearchIndexBackend).to receive(:enabled?).and_return(true) }

      it 'updates it when only a secondary organization changes' do
        expect { affiliation.join!(organization_c) }.to have_enqueued_job(SearchIndexJob).with('User', user.id)
      end

      it 'does not update it when the organizations stay the same' do
        expect { affiliation.join!(organization_a) }.not_to have_enqueued_job(SearchIndexJob).with('User', user.id)
      end

      it 'still updates it for an earlier save of the same transaction' do
        expect do
          User.transaction do
            user.update!(firstname: 'Renamed')
            affiliation.join!(organization_a)
          end
        end.to have_enqueued_job(SearchIndexJob).with('User', user.id)
      end
    end
  end

  describe 'tickets' do
    let(:secondaries) { [organization_b] }
    let!(:ticket)     { create(:ticket, customer: user, organization: organization_a) }

    before { Setting.set('ticket_organization_reassignment', true) }

    shared_examples 'keeping the organization of the ticket' do
      it 'keeps it right after the change', :aggregate_failures do
        expect(user.reload.organization_id).not_to eq(organization_a.id)
        expect(ticket.reload.organization_id).to eq(organization_a.id)
      end

      it 'keeps it when the ticket is saved later' do
        ticket.reload.update!(title: 'Changed')

        expect(ticket.reload).to have_attributes(title: 'Changed', organization_id: organization_a.id)
      end

      it 'keeps it when an agent replies later' do
        create(:ticket_article, :outbound_email, ticket: ticket.reload)

        expect(ticket.reload).to have_attributes(last_contact_agent_at: be_present, organization_id: organization_a.id)
      end
    end

    context 'when the primary organization is left' do
      before { affiliation.leave!(organization_a) }

      include_examples 'keeping the organization of the ticket'
    end

    context 'when the only organization is left' do
      let(:secondaries) { [] }

      before { affiliation.leave!(organization_a) }

      include_examples 'keeping the organization of the ticket'
    end

    context 'when the only organization is left and then finished' do
      let(:secondaries) { [] }

      before do
        affiliation.leave!(organization_a)
        affiliation.finish!(organization_a)
      end

      include_examples 'keeping the organization of the ticket'
    end

    context 'when a secondary organization is left' do
      let!(:other_ticket) { create(:ticket, customer: user, organization: organization_b) }

      before { affiliation.leave!(organization_b) }

      it 'keeps it right after the change', :aggregate_failures do
        expect(user.reload.all_organization_ids).to eq([organization_a.id])
        expect(other_ticket.reload.organization_id).to eq(organization_b.id)
      end

      it 'keeps it when the ticket is saved later' do
        other_ticket.reload.update!(title: 'Changed')

        expect(other_ticket.reload).to have_attributes(title: 'Changed', organization_id: organization_b.id)
      end
    end

    context 'when the primary organization is ended and replaced' do
      let(:secondaries) { [] }

      before do
        affiliation.finish!(organization_a)
        affiliation.join!(organization_b)
      end

      include_examples 'keeping the organization of the ticket'
    end

    context 'with a ticket in the other organization' do
      let!(:other_ticket) { create(:ticket, customer: user, organization: organization_b) }

      before { affiliation.leave!(organization_a) }

      it 'keeps it as well' do
        expect(other_ticket.reload.organization_id).to eq(organization_b.id)
      end

      it 'moves it as usual when somebody else changes the primary organization', :aggregate_failures do
        user.update!(organization: organization_c)

        expect(other_ticket.reload.organization_id).to eq(organization_c.id)
        expect(ticket.reload.organization_id).to eq(organization_a.id)
      end
    end

    it 'does not touch the global setting' do
      expect { affiliation.leave!(organization_a) }
        .not_to change { Setting.get('ticket_organization_reassignment') }
    end
  end
end
