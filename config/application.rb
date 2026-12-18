# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require_relative 'boot'

require 'rails/all'
require_relative '../lib/zammad/safe_mode'

# DO NOT REMOVE THIS LINE - see issue #2037
Bundler.setup

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

# Initializers for before the app gets set up.
Pathname(__dir__).glob('pre_initializers/*.rb').each do |file|
  require file
end

module Zammad
  class Application < Rails::Application
<<<<<<< be41b66e96267be9c35eda540e25cdde30b0b1b9
    # Adopted 8.1 framework defaults (NDESK-45): each of the seven changes has its
    # own example in spec/config/framework_defaults_spec.rb.
    config.load_defaults 8.1

    # NDESK-60: framing é governado por `frame-ancestors` na CSP; o X-Frame-Options não tem sintaxe
    # de allowlist e contradiria a política. Tem de vir DEPOIS do load_defaults, que substitui o hash
    # inteiro de default_headers (um delete antes dele é desfeito em silêncio).
    config.action_dispatch.default_headers.delete('X-Frame-Options')
=======
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1
>>>>>>> 4da8472dda2ec0fc509b9be51b7c2981b09c3e9b

    Rails.autoloaders.each do |autoloader|
      autoloader.ignore            "#{config.root}/app/frontend"
      autoloader.do_not_eager_load "#{config.root}/lib/core_ext"
      autoloader.collapse          "#{config.root}/lib/omniauth"
      autoloader.collapse          "#{config.root}/lib/generators"
      autoloader.inflector.inflect(
        'github_database' => 'GithubDatabase',
        'otrs'            => 'OTRS',
        'db'              => 'DB',
        'pgp'             => 'PGP',
      )
    end

    # Settings in config/environments/* take precedence over those specified here.
    # Application configuration can go into files in config/initializers
    # -- all .rb files in that directory are automatically loaded after loading

    # the framework and any gems in your application.

    # Custom directories with classes and modules you want to be autoloadable.
    config.add_autoload_paths_to_load_path = false

    config.autoload_lib(ignore: %w[tasks templates])

    config.active_job.queue_adapter = :delayed_job

    config.active_record.use_yaml_unsafe_load = true

    # Use custom logger to log Thread id next to Process pid
    config.log_formatter = ::Logger::Formatter.new

    # REST api path
    config.api_path = '/api/v1'

    # define cache store
    if ENV['MEMCACHE_SERVERS'].present? && !Zammad::SafeMode.enabled?
      require 'dalli' # Only load this gem when it is really used.
      config.cache_store = [:mem_cache_store, ENV['MEMCACHE_SERVERS'], { protocol: :meta, expires_in: 7.days }]
    else
      config.cache_store = [:zammad_file_store, Rails.root.join('tmp', "cache_file_store_#{Rails.env}"), { expires_in: 7.days }]
    end

    # define websocket session store
    # The web socket session store will only use redis if it is explicitly configured.
    redis_configured = ENV['REDIS_URL'].present? || ENV['REDIS_SENTINELS'].present?
    # Otherwise, or if forced via ZAMMAD_WEBSOCKET_SESSION_STORE_FORCE_FS_BACKEND, the FS back end will be used.
    legacy_ws_use_redis = redis_configured && ENV['ZAMMAD_WEBSOCKET_SESSION_STORE_FORCE_FS_BACKEND'].blank? && !Zammad::SafeMode.enabled?
    config.websocket_session_store = legacy_ws_use_redis ? :redis : :file
  end
end
