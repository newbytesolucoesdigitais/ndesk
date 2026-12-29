# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# The admin page of the NChat integration. Every action answers with the overview.
class Integration::NchatEventsController < ApplicationController
  prepend_before_action :authenticate_and_authorize!

  # GET /api/v1/integration/nchat/events
  def index
    render_overview
  end

  # POST /api/v1/integration/nchat/token
  def token
    Setting.set('nchat_token', SecureRandom.hex(32))
    render_overview
  end

  # POST /api/v1/integration/nchat/events/:id/retry
  def retry
    Service::Nchat::RetryEvent.execute(event: requested_event)
    render_overview
  end

  # POST /api/v1/integration/nchat/events/:id/resolve
  def resolve
    Service::Nchat::ResolveReview.with_current_user(current_user).execute(event: requested_event, decision: params[:decision])
    render_overview
  end

  private

  def requested_event
    Nchat::Event.find(params[:id])
  end

  def render_overview
    # Not Setting.get: its cache would show a replaced token for some seconds.
    token = Setting.find_by(name: 'nchat_token').state_current['value']

    render json: Nchat::Overview.new(token:).as_json
  end
end
