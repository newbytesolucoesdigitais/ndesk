# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class Integration::NchatController < ApplicationController
  MAX_BODY_SIZE = 64.kilobytes

  # The token in the header is the only credential: there is no session to keep up to date or to protect against
  #   forgery. http_log_config stays unset, as it would store the token with the other headers.
  skip_before_action :session_update, :user_device_log, :verify_csrf_token
  skip_after_action :set_csrf_token_headers

  # The order matters: without the token, a request learns nothing else.
  before_action :verify_token, :verify_enabled, :verify_content_type, :verify_body_size

  def create
    event = Service::Nchat::ReceiveEvent.execute(payload: request.request_parameters)
    raise Exceptions::UnprocessableContent, event.reason if event.rejected?

    render json: { result: 'accepted' }
  end

  private

  def verify_token
    # Not Setting.get: its cache would keep a replaced token valid for some seconds.
    token = Setting.find_by(name: 'nchat_token')&.state_current&.dig('value').to_s
    return if token.present? && ActiveSupport::SecurityUtils.secure_compare(request.headers['X-NChat-Token'].to_s, token)

    raise Exceptions::NotAuthorized, __('The provided token is invalid.')
  end

  def verify_enabled
    return if Setting.get('nchat_integration')

    raise Exceptions::UnprocessableContent, __('Feature is disabled, please contact your administrator!')
  end

  def verify_content_type
    return if request.content_mime_type == Mime[:json]

    raise Exceptions::UnprocessableContent, __('The request body must be JSON.')
  end

  def verify_body_size
    return if request.raw_post.bytesize <= MAX_BODY_SIZE

    raise Exceptions::UnprocessableContent, __('The request body is too large.')
  end
end
