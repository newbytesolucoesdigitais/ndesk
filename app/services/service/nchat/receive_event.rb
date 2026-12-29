# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Stores an event of NChat. NchatEventJob applies it.
class Service::Nchat::ReceiveEvent < Service::Base
  MAX_LENGTH     = 255
  MAX_ACCOUNT_ID = (2**31) - 1

  attr_reader :payload

  def initialize(payload:)
    @payload = payload
  end

  def execute
    raise Exceptions::UnprocessableContent, __('Unknown event.') if Nchat::Event::KINDS.exclude?(kind)

    event = Nchat::Event.create!(attributes)
    enqueue(event) if !event.rejected?
    event
  end

  private

  def kind
    payload['event']
  end

  def person?
    Nchat::Event::PERSON_KINDS.include?(kind)
  end

  # Only the fields which the rules use: the rest of the payload is not kept.
  def attributes
    reason = rejection_reason

    {
      kind:,
      account_id:,
      account_name: (text(account['name']) if %w[account_created account_user_created].include?(kind)),
      email:        (email if person?),
      person_name:  (text(user['name']) if kind == 'account_user_created'),
      status:       reason ? 'rejected' : 'pending',
      reason:,
    }
  end

  def rejection_reason
    return __('The account ID is missing or invalid.') if !account_id
    return __('The email address is missing or invalid.') if person? && !email_valid?

    nil
  end

  # An account event carries the account at the top level.
  def account
    person? ? object(payload['account']) : payload
  end

  def user
    object(payload['user'])
  end

  def object(value)
    value.is_a?(Hash) ? value : {}
  end

  def account_id
    value = account['id']
    value = value.to_i if value.is_a?(String) && value.match?(%r{\A\d+\z})

    value if value.is_a?(Integer) && value.between?(1, MAX_ACCOUNT_ID)
  end

  def email
    (decoded_email || raw_email.downcase.strip).delete("\u0000").first(MAX_LENGTH).presence
  end

  def email_valid?
    address = decoded_email
    return false if !address || address.length > MAX_LENGTH || address.include?("\u0000")

    EmailAddressValidation.new(address).valid?
  end

  # The same text as User#check_email stores, so that the user is found by it. That one raises for a domain which
  #   cannot be decoded, so such an address is not valid. SimpleIDN fails with more than its own error.
  def decoded_email
    return @decoded_email if defined?(@decoded_email)

    @decoded_email = decode_email
  end

  def decode_email
    EmailHelper::Idn.to_unicode(raw_email).downcase.strip
  rescue
    nil
  end

  def raw_email
    value = user['email']
    value.is_a?(String) ? value : ''
  end

  def text(value)
    return if !value.is_a?(String)

    value.delete("\u0000").squish.first(MAX_LENGTH).presence
  end

  def enqueue(event)
    NchatEventJob.perform_later(event.id)
  rescue => e
    # NchatEventsMaintenanceJob enqueues it again.
    Rails.logger.error e
  end
end
