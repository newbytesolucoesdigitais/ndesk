// Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

// NDesk: the accounted time belongs to the ticket, so it changes while somebody listens to an article.
window.onload = function() {
  App.Config.set('ui_ticket_zoom_attachments_preview', true)
  App.Config.set('api_path', '/api/v1')
  App.Config.set('time_accounting_types', false)

  App.User.refresh([
    { login: 'john.doe@example.com', firstname: 'John', lastname: 'Doe', email: 'john.doe@example.com', role_ids: [], active: true, id: 3 },
  ])
  App.TicketArticleType.refresh([{ name: 'phone', active: true, id: 2 }])
  App.TicketArticleSender.refresh([{ name: 'Agent', active: true, id: 1 }])
  App.Ticket.refresh([{ id: 1, title: 'ticket1', group_id: 1, customer_id: 3, state_id: 1, owner_id: 3 }])

  var article = function(id, attachments) {
    return {
      id: id, ticket_id: 1, type_id: 2, sender_id: 1, created_by_id: 3, internal: false,
      content_type: 'text/plain', body: 'text ' + id, preferences: {}, attachments: attachments,
      created_at: '2026-12-18T10:00:00.000Z', updated_at: '2026-12-18T10:00:00.000Z',
    }
  }
  App.TicketArticle.refresh([
    article(1, [{ id: 10, filename: 'audio.mp3', size: 1000, preferences: { 'Content-Type': 'audio/mpeg' } }]),
    article(2, []),
  ])

  var build = function(id) {
    var ticket = App.Ticket.find(1)
    ticket.currentView = function() { return 'agent' }
    ticket.editable = function() { return false }

    var el = $('<div></div>').appendTo('body')
    return { el: el, item: new App.ArticleViewItem({ ticket: ticket, object_id: id, el: el, time_accountings: [] }) }
  }

  QUnit.test('a changed accounted time keeps the audio player', function(assert) {
    var view = build(1)
    var audio = view.el.find('.js-audio-el')[0]
    assert.ok(audio, 'the article has a player')
    assert.equal(view.el.find('.js-accountedTime').length, 0, 'no accounted time yet')

    audio.volume = 0.3
    audio.playbackRate = 1.5

    view.item.updateTimeAccountings([{ ticket_article_id: 1, time_unit: '15.0' }])

    assert.strictEqual(view.el.find('.js-audio-el')[0], audio, 'same audio element')
    assert.equal(Math.round(audio.volume * 10), 3, 'volume kept')
    assert.equal(audio.playbackRate, 1.5, 'speed kept')
    assert.equal(view.el.find('.js-accountedTime').length, 2, 'accounted time shown once')
    assert.ok(/15/.test(view.el.find('.js-accountedTime').text()), 'value shown')
    assert.ok(view.el.find('.js-channelRow').hasClass('article-meta-row--columns'), 'row uses columns')

    view.item.updateTimeAccountings([{ ticket_article_id: 1, time_unit: '42.0' }])
    assert.equal(view.el.find('.js-accountedTime').length, 2, 'value replaced, not repeated')
    assert.ok(/42/.test(view.el.find('.js-accountedTime').text()), 'new value shown')

    view.item.updateTimeAccountings([])
    assert.equal(view.el.find('.js-accountedTime').length, 0, 'removed entry disappears')
    assert.notOk(view.el.find('.js-channelRow').hasClass('article-meta-row--columns'), 'row back to normal')
    assert.strictEqual(view.el.find('.js-audio-el')[0], audio, 'still the same audio element')
  })

  QUnit.test('an article without audio still shows the accounted time', function(assert) {
    var view = build(2)
    view.item.updateTimeAccountings([{ ticket_article_id: 2, time_unit: '7.0' }])

    assert.equal(view.el.find('.js-accountedTime').length, 2)
    assert.ok(/7/.test(view.el.find('.js-accountedTime').text()))
  })
}
