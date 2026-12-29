# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe 'Manage > Integration > NChat', type: :system do
  let(:email) { 'maria@example.com' }
  let(:user)  { create(:customer, email:, organization: create(:organization, idcaixa: '122')) }

  def open_page
    visit 'system/integration/nchat'

    expect(page).to have_css('.js-nchat')
  end

  # The page reads the interval from its class, so it has to be changed before the page is opened.
  def open_page_refreshing_every(milliseconds)
    visit 'dashboard'
    page.execute_script("App.Config.get('NavBarIntegrations').IntegrationNchat.controller.prototype.refreshInterval = #{milliseconds}")
    open_page
  end

  def count_requests
    page.execute_script(<<~JS)
      window.nchatRequests = []
      $(document).on('ajaxSend.nchatSpec', function(event, xhr, settings) {
        if (settings.url.indexOf('/integration/nchat/') !== -1) window.nchatRequests.push(settings.type + ' ' + settings.url)
      })
    JS
  end

  def requests(type)
    page.evaluate_script('window.nchatRequests').select { it.start_with?(type) }
  end

  # For what must not happen there is nothing to wait for but the time in which it would.
  def let_pass(milliseconds)
    page.execute_script("window.nchatPassed = false; setTimeout(function() { window.nchatPassed = true }, #{milliseconds})")
    wait.until { page.evaluate_script('window.nchatPassed') }
  end

  def row(event)
    find(".js-nchat tr[data-event-id='#{event.id}']")
  end

  def review_event
    Setting.set('nchat_integration', true)
    user
    event = create(:nchat_event, kind: 'account_user_deleted', email:)
    Service::Nchat::ApplyEvent.execute(event:)
    event.reload
  end

  def contain_notification(text)
    have_css('.noty_message', text:)
  end

  describe 'page' do
    before { Setting.set('nchat_token', 'f' * 64) }

    it 'is listed under the integrations and shows the URL and the masked token', :aggregate_failures do
      url = "#{Setting.get('http_type')}://#{Setting.get('fqdn')}/api/v1/integration/nchat"
      visit 'system/integration'
      click_on 'NChat'

      expect(page).to have_field('nchat_url', with: url, readonly: true)
      expect(page).to have_field('nchat_token', type: 'password', with: 'f' * 64, readonly: true)
      expect(page).to have_no_text('f' * 64)
      expect(page).to have_css('button.js-copy[aria-label="Copy to clipboard"][title="Copy to clipboard"]', count: 2)
      expect(page.evaluate_script("$('.js-nchat').parent().html()")).not_to include('f' * 64)
    end

    it 'copies the whole token', :aggregate_failures do
      open_page

      find("[name='nchat_token'] ~ .js-copy").click

      page.execute_script("$('<input id=\"pasted\" type=\"text\">').insertAfter('.js-nchat')")
      pasted = find_by_id('pasted').send_keys('').click.send_keys([magic_key, 'v'])

      expect(pasted.value).to eq('f' * 64)
    end

    it 'sends a single request for two clicks in the confirmation', :aggregate_failures do
      open_page
      count_requests
      # Otherwise the dialog is gone before the second click, which a person can make while it fades.
      page.execute_script('App.ControllerConfirm.prototype.close = function() {}')

      find('.js-generate').click
      modal_ready.find('.js-submit').click
      expect(page).to contain_notification('A new token was generated.')

      find('.modal .js-submit').click
      let_pass(500)

      expect(requests('POST').size).to eq(1)
    end

    it 'turns the integration on' do
      open_page
      check 'setting-switch', allow_label_click: true

      wait_for_setting('nchat_integration', true)
    end

    it 'replaces the token only after the confirmation', :aggregate_failures do
      open_page

      find('.js-generate:not(.btn--danger)').click
      in_modal { find('.js-cancel', match: :first).click }

      expect(Setting.find_by(name: 'nchat_token').state_current['value']).to eq('f' * 64)

      find('.js-generate').click
      in_modal do
        expect(page).to have_text('The current token stops working immediately.')
        find('.js-submit.btn--danger', text: 'Generate another').click
      end

      expect(page).to contain_notification('A new token was generated.')
      token = Setting.find_by(name: 'nchat_token').state_current['value']
      expect(token).to match(%r{\A\h{64}\z}).and(not_eq('f' * 64))
      expect(page).to have_field('nchat_token', type: 'password', with: token)
    end
  end

  describe 'events' do
    it 'shows what happened with each one', :aggregate_failures do
      applied  = create(:nchat_event, status: 'applied', decided_by: User.find_by(email: 'admin@example.com'), decided_at: Time.current)
      rejected = create(:nchat_event, status: 'rejected', email: nil, account_id: nil, reason: 'The email address is missing or invalid.')
      account  = create(:nchat_event, :account, status: 'failed', reason: 'Boom')

      open_page

      expect(row(applied)).to have_text('Person added').and(have_text('122')).and(have_text('person@example.com')).and(have_text('Applied')).and(have_text('Decided by Test Admin'))
      expect(row(rejected)).to have_text('Rejected').and(have_text('The email address is missing or invalid.'))
      expect(row(account)).to have_text('Account created').and(have_text('Failed')).and(have_text('Boom'))
      expect(page).to have_css('.js-summary', text: 'Failed: 1 · To review: 0 · Stalled: 0')
      expect(page).to have_no_css('.js-truncated')
    end

    it 'shows the data of NChat as text' do
      markup = '<img src=x onerror=alert(1)>'
      event  = create(:nchat_event, status: 'failed', email: "#{markup}@example.com", reason: markup, decided_by: create(:admin, firstname: '<b>Eve</b>'))

      open_page

      expect(row(event)).to have_text(markup, count: 2).and(have_text('<b>Eve</b>'))
      expect(page).to have_no_css('.js-nchat img', visible: :all)
    end

    it 'marks the stalled ones and counts them' do
      stalled = create(:nchat_event, updated_at: 11.minutes.ago)
      waiting = create(:nchat_event, email: 'joao@example.com')

      open_page

      expect(row(stalled)).to have_text('Pending').and(have_text('Stalled'))
      expect(row(waiting)).to have_text('Pending').and(have_no_text('Stalled'))
      expect(page).to have_css('.js-summary.alert--warning', text: 'Failed: 0 · To review: 0 · Stalled: 1')
    end

    it 'warns about the unresolved ones which do not fit the list' do
      create_list(:nchat_event, 203, status: 'failed')

      open_page

      expect(page).to have_css('.js-truncated', text: 'Unresolved events not shown in this list: 3')
    end

    it 'processes a failed one again, sending a single request for two clicks', :aggregate_failures do
      Setting.set('nchat_integration', true)
      event = create(:nchat_event, status: 'failed', attempts: 5, reason: 'Boom')
      open_page
      count_requests

      page.execute_script("$('.js-retry').trigger('click').trigger('click')")

      expect(page).to contain_notification('person@example.com: the event will be processed again.')
      expect(row(event)).to have_text('Pending').and(have_no_button)
      expect(requests('POST').size).to eq(1)
      expect(event.reload).to have_attributes(status: 'pending', attempts: 0)
    end

    it 'says that a retried event waits for the integration to be turned on' do
      create(:nchat_event, :account, status: 'failed', reason: 'Boom')
      open_page

      find('.js-retry').click

      expect(page).to contain_notification('Account 122: the event will be processed when the integration is turned on.')
    end

    it 'shows markup from outside literally in the dialog and in the notification', :aggregate_failures do
      address = '<img src=x onerror=alert(1)>[x](y)_a_b_c@example.com'
      event   = create(:nchat_event, kind: 'account_user_deleted', email: address, status: 'review', user: create(:customer))
      open_page

      row(event).find('.js-deactivate').click
      in_modal do
        expect(page).to have_text(address)
        expect(page).to have_no_css('.modal-body img, .modal-body u, .modal-body a', visible: :all)
        find('.js-submit').click
      end

      expect(page).to contain_notification("#{address} was not changed. The email address of this user has changed.")
      expect(page).to have_no_css('.noty_text img, .noty_text u, .noty_text a', visible: :all)
    end

    it 'deactivates the person only after the confirmation', :aggregate_failures do
      event = review_event
      open_page

      row(event).find('.js-deactivate:not(.btn--danger)').click
      in_modal { find('.js-cancel', match: :first).click }

      expect(row(event)).to have_text('Needs review')
      expect(user.reload).to be_active

      row(event).find('.js-deactivate').click
      in_modal do
        expect(page).to have_text(email)
        find('.js-submit.btn--danger', text: 'Deactivate').click
      end

      expect(page).to contain_notification('maria@example.com was deactivated.')
      expect(row(event)).to have_text('Applied')
      expect(user.reload).not_to be_active
    end

    it 'says why nothing changed when the person is not deactivated', :aggregate_failures do
      event = review_event
      open_page
      user.update!(email: 'maria.silva@example.com')

      row(event).find('.js-deactivate').click
      in_modal { find('.js-submit').click }

      expect(page).to contain_notification('maria@example.com was not changed. The email address of this user has changed.')
      expect(row(event)).to have_text('Ignored').and(have_text('The email address of this user has changed.'))
      expect(user.reload).to be_active
    end

    it 'keeps the person without a confirmation', :aggregate_failures do
      event = review_event
      open_page

      row(event).find('.js-keep').click

      expect(page).to contain_notification('maria@example.com was kept active.')
      expect(page).to have_no_css('.modal')
      expect(row(event)).to have_text('Ignored').and(have_text('Decided by'))
      expect(user.reload).to be_active
    end

    it 'does not say that an inactive person was kept active', :aggregate_failures do
      event = review_event
      open_page
      user.update!(active: false)

      row(event).find('.js-keep').click

      expect(page).to contain_notification('maria@example.com: The user is already inactive.')
      expect(page).to have_no_text('was kept active')
      expect(row(event)).to have_text('Ignored').and(have_text('The user is already inactive.'))
    end

    it 'shows the error when somebody else decided first', :aggregate_failures do
      event = review_event
      open_page
      event.update!(status: 'ignored', reason: 'Kept active by decision.')

      row(event).find('.js-keep').click

      expect(page).to contain_notification('Only events to be reviewed can be decided.')
      expect(row(event)).to have_text('Ignored')
    end
  end

  describe 'refresh' do
    it 'shows new events without reloading, keeping an open confirmation', :aggregate_failures do
      event = review_event
      open_page_refreshing_every(300)
      row(event).find('.js-deactivate').click
      modal_ready

      newer = create(:nchat_event, email: 'joao@example.com', status: 'failed', reason: 'Boom')

      expect(page).to have_css("tr[data-event-id='#{newer.id}']")
      expect(page).to have_css('.modal.in', text: email)

      in_modal { find('.js-submit').click }

      expect(page).to contain_notification('maria@example.com was deactivated.')
    end

    it 'gives the focus back to the same button after drawing again', :aggregate_failures do
      event = review_event
      open_page_refreshing_every(300)
      page.execute_script("$('tr[data-event-id=\"#{event.id}\"] .js-keep').trigger('focus')")

      newer = create(:nchat_event, email: 'joao@example.com', status: 'failed', reason: 'Boom')

      expect(page).to have_css("tr[data-event-id='#{newer.id}']")
      expect(page).to have_css("tr[data-event-id='#{event.id}'] .js-keep:focus")
    end

    it 'does not draw again when nothing changed', :aggregate_failures do
      create(:nchat_event, status: 'failed', reason: 'Boom')
      open_page_refreshing_every(300)
      page.execute_script("document.querySelector('.js-nchat').dataset.marker = 'kept'")
      count_requests

      wait.until { requests('GET').size >= 2 }

      expect(page).to have_css('.js-nchat[data-marker="kept"]')
    end

    it 'stops after leaving the page and starts again on return', :aggregate_failures do
      open_page_refreshing_every(300)
      count_requests
      wait.until { requests('GET').present? }

      visit 'dashboard'
      expect(page).to have_no_css('.js-nchat')
      before_waiting = requests('GET').size
      let_pass(1500)

      expect(requests('GET').size).to eq(before_waiting)

      event = create(:nchat_event, status: 'failed', reason: 'Boom')
      visit 'system/integration/nchat'

      expect(page).to have_css("tr[data-event-id='#{event.id}']")
    end

    it 'stops after going to another admin page' do
      open_page_refreshing_every(300)
      count_requests

      visit 'system/integration/check_mk'
      expect(page).to have_no_css('.js-nchat', visible: :all)
      before_waiting = requests('GET').size
      let_pass(1500)

      expect(requests('GET').size).to eq(before_waiting)
    end
  end

  describe 'failures' do
    def fail_overview
      allow_any_instance_of(Nchat::Overview).to receive(:as_json).and_raise(StandardError, 'boom')
    end

    def restore_overview
      allow_any_instance_of(Nchat::Overview).to receive(:as_json).and_call_original
    end

    it 'warns once, without dialogs, while the list cannot be updated', :aggregate_failures do
      create(:nchat_event, status: 'failed', reason: 'Boom')
      open_page_refreshing_every(300)
      count_requests
      fail_overview

      wait.until { requests('GET').size >= 4 }

      expect(page).to have_css('.js-stale', text: 'The list could not be updated', count: 1)
      expect(page).to have_no_css('.modal')
      expect(page).to have_css('.js-nchat tr[data-event-id]', count: 1)

      event = create(:nchat_event, email: 'joao@example.com', status: 'failed', reason: 'Boom')
      restore_overview

      expect(page).to have_css("tr[data-event-id='#{event.id}']")
      expect(page).to have_no_css('.js-stale')
    end

    it 'warns when the list cannot be read at all, and shows it once it can', :aggregate_failures do
      fail_overview
      visit 'dashboard'
      page.execute_script("App.Config.get('NavBarIntegrations').IntegrationNchat.controller.prototype.refreshInterval = 300")
      count_requests
      visit 'system/integration/nchat'

      wait.until { requests('GET').size >= 3 }

      expect(page).to have_css('.js-stale', count: 1)
      expect(page).to have_no_css('.modal')

      restore_overview

      expect(page).to have_css('.js-nchat')
      expect(page).to have_no_css('.js-stale')
    end

    it 'removes the warning about an old list with the answer to a click', :aggregate_failures do
      open_page_refreshing_every(300)
      fail_overview
      expect(page).to have_css('.js-stale')

      # The next refresh after the pending one is too late to remove it.
      page.execute_script("App.Config.get('NavBarIntegrations').IntegrationNchat.controller.prototype.refreshInterval = 600000")
      let_pass(1000)
      restore_overview

      find('.js-generate').click
      in_modal { find('.js-submit').click }

      expect(page).to contain_notification('A new token was generated.')
      expect(page).to have_no_css('.js-stale')
    end

    it 'reports an expired session only once after a click', :aggregate_failures do
      event = review_event
      open_page
      page.execute_script("window.nchatInvalid = 0; App.Event.bind('auth:session_invalid', function() { window.nchatInvalid += 1 }, 'nchatSpec')")
      # What the server answers then. The fake login of the specs survives the removal of the session.
      allow_any_instance_of(Integration::NchatEventsController).to receive(:authentication_check).and_raise(Exceptions::Forbidden, 'Authentication required')
      # It asks synchronously for the session, which the fake login would give back.
      page.execute_script('App.Auth.loginCheck = function(callback) { callback() }')

      row(event).find('.js-keep').click

      wait.until { page.evaluate_script('window.nchatInvalid').positive? }
      let_pass(1000)
      expect(page.evaluate_script('window.nchatInvalid')).to eq(1)
    end

    it 'does not claim to know the result when the answer to a click is lost', :aggregate_failures do
      event = review_event
      open_page
      allow_any_instance_of(Service::Nchat::ResolveReview).to receive(:execute).and_raise(StandardError, 'boom')

      row(event).find('.js-keep').click

      expect(page).to contain_notification('The result could not be confirmed. Check the list before trying again.')
      expect(page).to have_no_css('.modal')
      expect(row(event)).to have_text('Needs review')
    end
  end

  describe 'permission', authenticated_as: :user_admin do
    let(:user_admin) { create(:user, roles: [create(:role, permission_names: ['admin.user'])]) }

    it 'does not show the page without the permission of the integrations', :aggregate_failures do
      visit 'system/integration/nchat'

      expect(page).to have_css('h1', text: 'Users')
      expect(page).to have_no_css('.js-nchat', visible: :all)
      expect(page).to have_no_link(href: '#system/integration')
    end
  end
end
