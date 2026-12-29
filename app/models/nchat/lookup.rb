# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# The only way the integration finds records: by the exact value, never by a search.
module Nchat::Lookup
  def self.organization(account_id)
    return if account_id.blank?

    only_one(Organization.where(idcaixa: account_id.to_s), __('More than one organization has this account ID.'))
  end

  # Locks the row until the end of the transaction, as the user forms do. If it has to wait for one of them, PostgreSQL
  #   compares the email address again afterwards, so whoever got another one is not found.
  def self.user(email)
    return if email.blank?

    only_one(User.where(email:).lock, __('More than one user has this email address.'))
  end

  def self.only_one(relation, message)
    records = relation.limit(2).to_a
    raise Nchat::UnresolvableError, message if records.many?

    records.first
  end
  private_class_method :only_one
end
