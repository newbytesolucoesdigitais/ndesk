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
      success: (overview) =>
        @update(overview)
        @scheduleRefresh()
      error: (xhr, status) =>
        @scheduleRefresh() if status isnt 'abort'
    )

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

  confirmToken: (e) =>
    e.preventDefault()

    @confirm(
      head:         __('Generate another')
      message:      __('The current token stops working immediately. NChat is accepted again once the new token is configured there.')
      buttonSubmit: __('Generate another')
      callback:     =>
        @send('token', {}, => @notify(type: 'success', msg: __('A new token was generated.')))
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
    new App.ControllerConfirm(_.extend(options,
      buttonClass: 'btn--danger'
      container:   @el.closest('.content')
    ))

  retry: (e) =>
    e.preventDefault()
    id = @eventOf(e)?.id
    return if !id

    @send("events/#{id}/retry", {}, (overview) => @notifyResult(overview, id))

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
      success: (overview) =>
        @busy = false
        @update(overview)
        @$('.js-action').prop('disabled', false)
        done(overview)
        @scheduleRefresh()
      error: (xhr, status) =>
        return if status is 'abort'
        @busy = false
        @$('.js-action').prop('disabled', false)
        @notify(type: 'error', msg: xhr.responseJSON?.error || __('The action could not be completed.'))
        @load()
    )

  notifyResult: (overview, id, decision) =>
    event = _.findWhere(overview.events, id: id)
    return if !event

    reason = App.i18n.translatePlain(event.reason)

    switch event.status
      when 'applied'
        @notify(type: 'success', msg: __('The event was applied.'))
      when 'pending'
        @notify(type: 'info', msg: __('The event will be processed again.'))
      when 'ignored'
        return @notify(type: 'info', msg: reason) if decision isnt 'deactivate'

        @notify(type: 'warning', msg: App.i18n.translatePlain('Nothing was changed. %s', reason), sticky: true)
      else
        @notify(type: 'warning', msg: reason, sticky: true)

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
