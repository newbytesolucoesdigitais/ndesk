# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Nchat extends App.ControllerIntegrationBase
  featureIntegration: 'nchat_integration'
  featureName: __('NChat')
  description: [
    [__('Creates and deactivates organizations and users from the events of NChat.')]
  ]
  refreshInterval: 20000

  events:
    'click .js-copy':       'copyInputToClipboard'
    'click .js-generate':   'confirmToken'
    'click .js-retry':      'retry'
    'click .js-deactivate': 'confirmDeactivation'
    'click .js-keep':       'keep'

  kinds:
    account_created:      __('Account created')
    account_deleted:      __('Account deleted')
    account_user_created: __('Person added')
    account_user_deleted: __('Person removed')

  statuses:
    pending:  __('Pending')
    applied:  __('Applied')
    ignored:  __('Ignored')
    rejected: __('Rejected')
    review:   __('Needs review')
    failed:   __('Failed')

  render: =>
    super
    @load()

  load: =>
    @ajax(
      id:    'nchat_events'
      type:  'GET'
      url:   "#{@apiPath}/integration/nchat/events"
      # The page warns by itself, as the global error dialog would stack one on every refresh.
      failResponseNoTrigger: true
      success: (overview) =>
        @$('.js-state').empty()
        @update(overview)
        @scheduleRefresh()
      error: (xhr, status) =>
        return if status is 'abort'
        @checkSession(xhr)
        @showStale()
        @scheduleRefresh()
    )

  showStale: =>
    return if @$('.js-stale').length

    message = App.i18n.translatePlain('The list could not be updated and may be out of date. Trying again shortly.')
    @$('.js-state').html($('<div class="js-stale alert alert--warning" role="alert">').text(message))

  # Done by the global error handler, which these requests skip.
  checkSession: (xhr) ->
    return if !App.Session.get()?.id
    return if xhr.status isnt 401 and xhr.status isnt 403

    App.Event.trigger('auth:session_invalid') if xhr.status is 401 or xhr.responseJSON?.error is __('Authentication required')

  scheduleRefresh: =>
    @delay(@refresh, @refreshInterval, 'nchat_refresh')

  # The admin area is only hidden, not released, when the person goes somewhere else.
  # Coming back to this page creates a new controller.
  refresh: =>
    return if !@el.is(':visible')

    @load()

  update: (overview) =>
    return if _.isEqual(overview, @overview)
    @overview = overview

    unresolved = _.filter(overview.events, (event) -> event.stalled or event.status in ['failed', 'review'])
    total      = overview.counts.failed + overview.counts.review + overview.counts.stalled

    focused = @focusedButton()

    @$('.js-list').html App.view('integration/nchat')(
      url:       overview.url
      events:    overview.events
      counts:    overview.counts
      attention: total > 0
      truncated: total - unresolved.length
      kinds:     @kinds
      statuses:  @statuses
    )

    # Set as a value, so that the token is in no attribute of the page.
    @$('[name=nchat_token]').val(overview.token)
    @$(focused).trigger('focus') if focused

  # The selector of the button which has the focus, to find the same one after drawing again.
  focusedButton: ->
    button = @$('.js-list button:focus')
    action = button.attr('class')?.match(/js-(generate|retry|deactivate|keep)/)?[0]
    return if !action

    id = button.closest('tr').data('event-id')
    return ".#{action}" if !id

    "tr[data-event-id='#{id}'] .#{action}"

  confirmToken: (e) =>
    e.preventDefault()

    @confirm(
      head:         __('Generate another')
      message:      __('The current token stops working immediately. NChat is accepted again once the new token is configured there.')
      buttonSubmit: __('Generate another')
      callback:     =>
        @send('token', {}, => @inform('success', App.i18n.translatePlain('A new token was generated.')))
    )

  confirmDeactivation: (e) =>
    e.preventDefault()
    event = @eventOf(e)
    return if !event

    @confirm(
      head:          __('Deactivate')
      contentInline: App.Utils.htmlEscape(App.i18n.translatePlain('%s will no longer be able to sign in. Nothing is deleted.', event.email))
      buttonSubmit:  __('Deactivate')
      callback:      => @resolve(event.id, 'deactivate')
    )

  confirm: (options) ->
    # The dialog still takes clicks while it fades out.
    options.callback = _.once(options.callback)

    new App.ControllerConfirm(_.extend(options,
      buttonClass: 'btn--danger'
      container:   @el.closest('.content')
    ))

  retry: (e) =>
    e.preventDefault()
    id = @eventOf(e)?.id
    return if !id

    @send("events/#{id}/retry", {}, (overview) => @notifyResult(overview, id, 'retry'))

  keep: (e) =>
    e.preventDefault()
    id = @eventOf(e)?.id
    return if !id

    @resolve(id, 'keep')

  resolve: (id, decision) =>
    @send("events/#{id}/resolve", { decision: decision }, (overview) => @notifyResult(overview, id, decision))

  eventOf: (e) ->
    id = $(e.currentTarget).closest('tr').data('event-id')
    _.findWhere(@overview.events, id: id)

  send: (path, data, done) =>
    return if @busy
    @busy = true
    @$('.js-action').prop('disabled', true)

    # An answer read before this change must not be drawn after it.
    @clearDelay('nchat_refresh')
    App.Ajax.abort('nchat_events')

    @ajax(
      type:        'POST'
      url:         "#{@apiPath}/integration/nchat/#{path}"
      data:        JSON.stringify(data)
      processData: true
      failResponseNoTrigger: true
      success: (overview) =>
        @busy = false
        @$('.js-state').empty()
        @update(overview)
        @$('.js-action').prop('disabled', false)
        done(overview)
        @scheduleRefresh()
      error: (xhr, status) =>
        return if status is 'abort'
        @busy = false
        @$('.js-action').prop('disabled', false)
        @checkSession(xhr)
        @notifyFailure(xhr)
        @load()
    )

  notifyFailure: (xhr) =>
    error = xhr.responseJSON?.error
    return @inform('error', App.i18n.translatePlain(error)) if xhr.status is 422 and error
    return @inform('error', App.i18n.translatePlain('The action could not be completed.')) if 400 <= xhr.status < 500

    # The change may have been made before the answer was lost.
    @inform('warning', App.i18n.translatePlain('The result could not be confirmed. Check the list before trying again.'), sticky: true)

  notifyResult: (overview, id, action) =>
    event = _.findWhere(overview.events, id: id)
    return if !event

    subject = event.email or App.i18n.translatePlain('Account %s', event.account_id)
    reason  = App.i18n.translatePlain(event.reason)

    if action is 'deactivate'
      return @inform('success', App.i18n.translatePlain('%s was deactivated.', subject)) if event.status is 'applied'

      return @inform('warning', App.i18n.translatePlain('%s was not changed. %s', subject, reason), sticky: true)

    switch event.status
      when 'pending'
        if App.Setting.get('nchat_integration')
          @inform('info', App.i18n.translatePlain('%s: the event will be processed again.', subject))
        else
          @inform('warning', App.i18n.translatePlain('%s: the event will be processed when the integration is turned on.', subject), sticky: true)
      when 'applied'
        @inform('success', App.i18n.translatePlain('%s: the event was applied.', subject))
      when 'ignored'
        kept    = action is 'keep' and event.reason is 'Kept active by decision.'
        message = if kept then App.i18n.translatePlain('%s was kept active.', subject) else "#{subject}: #{reason}"
        @inform('info', message)
      else
        @inform('warning', "#{subject}: #{reason}", sticky: true)

  # Addresses and reasons come from outside, so App.Notify must not read markup in them.
  inform: (type, message, options = {}) ->
    @notify(_.extend(type: type, msg: message, literal: true, options))

class State
  @current: ->
    App.Setting.get('nchat_integration')

App.Config.set(
  'IntegrationNchat'
  {
    name: __('NChat')
    target: '#system/integration/nchat'
    description: __('Creates and deactivates organizations and users from the events of NChat.')
    controller: Nchat
    state: State
    permission: ['admin.integration.nchat']
  }
  'NavBarIntegrations'
)
