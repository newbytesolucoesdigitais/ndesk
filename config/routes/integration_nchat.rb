# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

Zammad::Application.routes.draw do
  api_path = Rails.configuration.api_path

  match api_path + '/integration/nchat', to: 'integration/nchat#create', via: :post, defaults: { format: 'json' }
  match api_path + '/integration/nchat/events',             to: 'integration/nchat_events#index',   via: :get
  match api_path + '/integration/nchat/token',              to: 'integration/nchat_events#token',   via: :post
  match api_path + '/integration/nchat/events/:id/retry',   to: 'integration/nchat_events#retry',   via: :post
  match api_path + '/integration/nchat/events/:id/resolve', to: 'integration/nchat_events#resolve', via: :post
end
