# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

# Runs on real commits, with one database connection per thread, so that the lock is really contended. Nothing here is
# rolled back by RSpec: the around below removes it all.
RSpec.describe 'NChat events concurrency', :aggregate_failures, type: :model do
  self.use_transactional_tests = false

  around do |example|
    baseline = created_models.index_with { |model| model.maximum(:id).to_i }

    begin
      Setting.set('nchat_integration', true)
      ensure_threads_exited { example.run }
    ensure
      Setting.set('nchat_integration', false)
      remove_created_records(baseline)
    end
  end

  let(:email) { 'maria@example.com' }

  # Everything an example creates has an id above the highest one seen before it. The users take their memberships,
  # profile and events along, and the jobs go last, as removing the rest enqueues more.
  # The lookups created on demand (ObjectLookup, History::Type, History::Attribute) stay: any example would recreate them.
  def created_models
    [Nchat::Event, User, Organization, History, ActivityStream, AuditLog, Delayed::Job, ActiveJobLock]
  end

  def remove_created_records(baseline)
    UserInfo.ensure_current_user_id do
      created_models.each do |model|
        model.where('id > ?', baseline[model]).find_each(&:destroy!)
      end
    end

    TransactionDispatcher.reset
  end

  def wait_seconds
    10
  end

  def in_thread(pids: Queue.new)
    Thread.new do
      Thread.current.report_on_exception = false

      ActiveRecord::Base.connection_pool.with_connection do |connection|
        pids << connection.raw_connection.backend_pid

        yield
      end
    end
  end

  # Holds the thread marked with :hold_nchat_event after its rule changed the records, before the event is stored.
  def hold_after(rule, held:, release:)
    allow(rule).to receive(:execute).and_wrap_original do |original, **kwargs|
      original.call(**kwargs).tap do
        next if !Thread.current[:hold_nchat_event]

        held << true
        release.pop(timeout: wait_seconds)
      end
    end
  end

  def await(queue)
    queue.pop(timeout: wait_seconds) || raise("Nothing arrived in #{wait_seconds} s.")
  end

  # Ends without an answer as soon as the thread ends: without the lock it never waits for anything.
  def lock_awaited_by(thread, pid)
    deadline = wait_seconds.seconds.from_now

    while thread.alive? && Time.current < deadline
      event = ActiveRecord::Base.connection.select_value(
        "SELECT wait_event FROM pg_stat_activity WHERE pid = #{pid.to_i} AND wait_event_type = 'Lock'"
      )
      return event if event

      sleep 0.01
    end

    nil
  end

  def finish(*threads)
    threads.each do |thread|
      expect(thread.join(wait_seconds)).to eq(thread), "#{thread.inspect} did not end in #{wait_seconds} s."
      thread.value
    end
  end

  # Applies the event up to just before its commit, runs the block in another thread, and tells what this one waited for.
  # In the meantime, before the commit, something else may happen.
  def apply_while(event, rule:, meanwhile: nil, &)
    held    = Queue.new
    release = Queue.new
    pids    = Queue.new
    hold_after(rule, held:, release:)

    first = in_thread do
      Thread.current[:hold_nchat_event] = true
      Service::Nchat::ApplyEvent.execute(event:)
    end
    await(held)

    second  = in_thread(pids:, &)
    awaited = lock_awaited_by(second, await(pids))

    meanwhile&.call
    release << true
    finish(first, second)

    awaited
  end

  # Applies the event while somebody else saves the user, whose commit comes once the event waits for it.
  def apply_during_edit(event, *changes)
    # The forms lock the user too.
    edit = -> { User.find(user.id).tap { |edited| edited.with_lock { changes.each { edited.update!(it) } } } }

    with_uncommitted_concurrent_write(edit) { Service::Nchat::ApplyEvent.execute(event:) }
  end

  # The second event is loaded while the first one is not committed yet, as in the job.
  def apply_both(first, second, rule:)
    apply_while(first, rule:) { Service::Nchat::ApplyEvent.execute(event: Nchat::Event.find(second.id)) }
  end

  describe 'a person created by the integration, in two accounts' do
    let(:organizations) { %w[122 134].map { |idcaixa| create(:organization, idcaixa:) } }
    let(:user)          { create(:customer, email:, organization: organizations.first, organizations: [organizations.last]) }

    before do
      create(:nchat_profile, user:, created_by_integration: true)
      organizations.each { |organization| create(:nchat_membership, user:, organization:) }
    end

    it 'is deactivated by two simultaneous removals' do
      events = [122, 134].map { |account_id| create(:nchat_event, kind: 'account_user_deleted', account_id:, email:) }

      expect(apply_both(*events, rule: Service::Nchat::PersonRemoved)).to eq('advisory')

      expect(events.map { it.reload.status }).to eq(%w[applied applied])
      expect(User.find(user.id)).to have_attributes(active: false, nchat_deactivated?: true)
    end
  end

  describe 'a person created by the integration, in one account' do
    let(:user) { create(:customer, email:, organization: create(:organization, idcaixa: '122')) }

    before { create(:nchat_profile, user:, created_by_integration: true) }

    it 'keeps the deactivation of somebody else who saves the user during the removal' do
      event = create(:nchat_event, kind: 'account_user_deleted', email:)

      apply_during_edit(event, { active: false })

      expect(event.reload.status).to eq('applied')
      expect(User.find(user.id)).to have_attributes(active: false, nchat_deactivated?: false)
    end

    it 'stays active if the email address changes during the removal' do
      event = create(:nchat_event, kind: 'account_user_deleted', email:)

      apply_during_edit(event, { email: 'maria.new@example.com' })

      expect(event.reload).to have_attributes(status: 'ignored', reason: 'No user with this email address exists.', user_id: nil)
      expect(User.find(user.id)).to have_attributes(active: true, email: 'maria.new@example.com', nchat_memberships: [])
    end

    it 'stays active if they become an agent during the removal' do
      event = create(:nchat_event, kind: 'account_user_deleted', email:)

      apply_during_edit(event, { roles: Role.where(name: 'Agent') })

      expect(event.reload).to have_attributes(status: 'ignored', reason: Nchat::Protection::REASON)
      expect(User.find(user.id)).to have_attributes(active: true, nchat_memberships: [])
    end

    it 'stays in the other organization which somebody adds during the removal' do
      event = create(:nchat_event, kind: 'account_user_deleted', email:)
      other = create(:organization)

      apply_during_edit(event, { organization_ids: [other.id] })

      expect(event.reload.status).to eq('applied')
      expect(User.find(user.id)).to have_attributes(active: true, all_organization_ids: [other.id])
    end

    it 'stays inactive if somebody else activates and deactivates the user during the entry' do
      event = create(:nchat_event, email:)
      user.nchat_deactivate!

      apply_during_edit(event, { active: true }, { active: false })

      expect(event.reload).to have_attributes(status: 'ignored', reason: 'The user was deactivated outside of this integration.')
      expect(User.find(user.id)).to have_attributes(active: false, nchat_deactivated?: false)
    end
  end

  describe 'the buttons of the page' do
    let(:admin) { create(:admin) }

    it 'makes a decision wait for the event which is being applied, and see its result' do
      organizations = %w[122 134].map { |idcaixa| create(:organization, idcaixa:) }
      user          = create(:customer, email:, organization: organizations.first)
      review        = create(:nchat_event, kind: 'account_user_deleted', email:)
      Service::Nchat::ApplyEvent.execute(event: review)
      added = create(:nchat_event, account_id: organizations.last.idcaixa, email:)
      admin
      refusal = nil

      awaited = apply_while(added, rule: Service::Nchat::PersonAdded) do
        Service::Nchat::ResolveReview.with_current_user(admin).execute(event: Nchat::Event.find(review.id), decision: 'deactivate')
      rescue Exceptions::UnprocessableContent => e
        refusal = e.message
      end

      expect(awaited).to eq('advisory')
      expect(refusal).to eq('Only events to be reviewed can be decided.')
      expect(User.find(user.id)).to be_active
    end

    it 'keep the deactivation of somebody else who saves the user during the decision' do
      user   = create(:customer, email:, organization: create(:organization, idcaixa: '122'))
      review = create(:nchat_event, kind: 'account_user_deleted', email:)
      Service::Nchat::ApplyEvent.execute(event: review)
      admin
      deactivation = -> { User.find(user.id).tap { |edited| edited.with_lock { edited.update!(active: false) } } }

      with_uncommitted_concurrent_write(deactivation) do
        Service::Nchat::ResolveReview.with_current_user(admin).execute(event: review, decision: 'deactivate')
      end

      expect(review.reload).to have_attributes(status: 'ignored', reason: 'The user is already inactive.')
      expect(User.find(user.id)).to have_attributes(active: false, nchat_deactivated?: false)
    end

    it 'makes a retry wait for the event which is being applied' do
      failed = create(:nchat_event, status: 'failed', attempts: 5, email:)
      event  = create(:nchat_event, :account)

      awaited = apply_while(event, rule: Service::Nchat::AccountCreated) do
        Service::Nchat::RetryEvent.execute(event: Nchat::Event.find(failed.id))
      end

      expect(awaited).to eq('advisory')
      expect(failed.reload.status).to eq('pending')
    end
  end

  describe 'a created account' do
    def expect_one_organization
      expect(Organization.where(idcaixa: '122').count).to eq(1)
    end

    it 'gets one organization if two jobs apply the same event' do
      event = create(:nchat_event, :account)

      expect(apply_both(event, event, rule: Service::Nchat::AccountCreated)).to eq('advisory')

      expect(Service::Nchat::AccountCreated).to have_received(:execute).once
      expect(event.reload.status).to eq('applied')
      expect_one_organization
    end

    it 'is not reported as failed by another job, whose last attempt fails before the commit' do
      event = create(:nchat_event, :account, attempts: 4)

      allow(Service::Nchat::ApplyEvent).to receive(:execute).and_wrap_original do |original, **kwargs|
        raise 'Late' if !Thread.current[:hold_nchat_event]

        original.call(**kwargs)
      end

      awaited = apply_while(event, rule: Service::Nchat::AccountCreated) { NchatEventJob.perform_now(event.id) }

      expect(awaited).to eq('advisory')
      expect(event.reload).to have_attributes(status: 'applied', reason: nil, attempts: 4)
    end

    it 'waits, without a counted attempt, if the integration is turned off before the lock is free' do
      first  = create(:nchat_event, :account, account_id: 134)
      second = create(:nchat_event, :account, attempts: 2)

      awaited = apply_while(first, rule: Service::Nchat::AccountCreated, meanwhile: -> { switch_nchat_off_elsewhere }) do
        # The workers run their jobs with this cache.
        ActiveRecord::Base.cache { NchatEventJob.perform_now(second.id) }
      end

      expect(awaited).to eq('advisory')
      expect(first.reload.status).to eq('applied')
      expect(second.reload).to have_attributes(status: 'pending', reason: nil, attempts: 2)
      expect(Organization.where(idcaixa: '122')).to be_empty
    end

    it 'gets one organization if the event arrived twice' do
      events = create_list(:nchat_event, 2, :account)

      expect(apply_both(*events, rule: Service::Nchat::AccountCreated)).to eq('advisory')

      expect(events.map { it.reload.status }).to eq(%w[applied applied])
      expect_one_organization
    end
  end
end
