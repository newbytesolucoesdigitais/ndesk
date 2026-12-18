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

  QUnit.test('open article details follow the changed accounted time', function(assert) {
    var done = assert.async()
    App.Config.set('time_accounting_types', true)
    App.TicketTimeAccountingType.refresh([{ id: 7, name: 'A rather long activity type that needs more than one line', active: true }])

    var view = build(1)
    view.el.width(320)

    var clip    = view.el.find('.article-meta-clip.bottom')
    var details = view.el.find('.article-content-meta.bottom')
    var fits    = function() { return Math.abs(clip.height() - details.outerHeight()) <= 1 }

    view.item.toggleMeta({
      target: view.el.find('.textBubble').get(0), preventDefault: function() {}, stopPropagation: function() {},
    })

    var waited = 0
    var timer  = setInterval(function() {
      waited += 50
      if ((!details.outerHeight() || !fits()) && waited < 5000) return
      clearInterval(timer)

      assert.ok(view.el.hasClass('state--folde-out'), 'details are open')
      assert.ok(fits(), 'opened with the height of the content')
      var heightBefore = clip.height()

      view.item.updateTimeAccountings([{ ticket_article_id: 1, time_unit: '15.0', type_id: 7 }])
      assert.ok(/rather long activity type/.test(details.text()), 'activity type shown')
      assert.ok(clip.height() > heightBefore, 'grows with the new lines')
      assert.ok(fits(), 'nothing is cut off')

      view.item.updateTimeAccountings([{ ticket_article_id: 1, time_unit: '15.0' }])
      assert.ok(fits(), 'follows a removed activity type')

      view.item.updateTimeAccountings([])
      assert.equal(Math.round(clip.height()), Math.round(heightBefore), 'no empty space left behind')

      App.Config.set('time_accounting_types', false)
      done()
    }, 50)
  })

  QUnit.test('accounted time changed while the article details open, close or stay closed', function(assert) {
    var done    = assert.async()
    var view    = build(1)
    var clip    = view.el.find('.article-meta-clip.bottom')
    var details = view.el.find('.article-content-meta.bottom')
    view.el.width(320)

    var toggle = function() {
      view.item.toggleMeta({
        target: view.el.find('.textBubble').get(0), preventDefault: function() {}, stopPropagation: function() {},
      })
    }
    var change = function(entries) { view.item.updateTimeAccountings(entries) }
    var fits   = function() { return Math.abs(clip.height() - details.outerHeight()) <= 1 }

    // runs the steps one by one, each as soon as no animation is left
    var run = function(steps) {
      if (!steps.length) return done()
      var waited = 0
      var timer  = setInterval(function() {
        waited += 50
        var moving = view.el.find('.velocity-animating').length || view.el.hasClass('velocity-animating')
        if (moving && waited < 5000) return
        clearInterval(timer)
        assert.notOk(moving, 'animation finished')
        steps[0]()
        run(steps.slice(1))
      }, 50)
    }

    toggle()
    change([{ ticket_article_id: 1, time_unit: '15.0' }])

    run([
      function() {
        assert.ok(clip.height() > 0 && fits(), 'changed while opening: ends with the height of the content')
        toggle()
        change([])
      },
      function() {
        assert.equal(clip.height(), 0, 'changed while closing: still closes')
        assert.ok(details.hasClass('hide'), 'details are hidden')
        change([{ ticket_article_id: 1, time_unit: '42.0' }])
        assert.equal(clip.height(), 0, 'changed while closed: stays closed')
        toggle()
      },
      function() {
        assert.ok(/42/.test(details.text()), 'opens with the value set while closed')
        assert.ok(clip.height() > 0 && fits(), 'opens with the height of the content')
      },
    ])
  })

  QUnit.test('an article without audio still shows the accounted time', function(assert) {
    var view = build(2)
    view.item.updateTimeAccountings([{ ticket_article_id: 2, time_unit: '7.0' }])

    assert.equal(view.el.find('.js-accountedTime').length, 2)
    assert.ok(/7/.test(view.el.find('.js-accountedTime').text()))
  })
}
