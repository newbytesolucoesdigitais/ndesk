# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class RackAttackSetup
  def self.setup
    RackAttackSetup::FormEndpoint.setup
    RackAttackSetup::PublicEndpoint.setup
  end

  # This method checks if the request path matches the throttle path.
  # Rails allows paths to have a format extension (e.g. .json)
  # This would allow an attacker to bypass the throttle by adding a format extension to the path.
  # In this method, the format extension is removed from the path before comparing it to the throttled path.
  #
  # https://github.com/zammad/zammad/issues/6199
  def self.path_matches?(request_path, throttle_path)
    request_path_without_format = request_path.sub(%r{\.[^/]+$}, '')
    request_path_without_format == throttle_path || request_path_without_format.start_with?("#{throttle_path}/")
  end

  # NDesk (NDESK-45): Rack never parses JSON bodies, so Rack::Request#params and the controller's params can
  #   disagree about the same request. Read the field the way the controller will see it.
  def self.field_value(request, field)
    # At middleware time path_parameters is still empty, so a controller's skip_parameter_encoding
    #   (nothing in this app declares it today) would not apply to this parse.
    ActionDispatch::Request.new(request.env).params[field]
  rescue ActionController::BadRequest, ActionDispatch::Http::Parameters::ParseError
    # Malformed request: Rails answers with 400 before any controller runs, keep the Rack value as the key.
    request.params[field]
  end

  # Normalize to protect against rate limit bypasses.
  def self.normalize_param(param)
    param.to_s.downcase.gsub(%r{\s+}, '')
  end
end
