# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

FactoryBot.define do
  factory :'nchat/event', aliases: %i[nchat_event] do
    kind         { 'account_user_created' }
    account_id   { 122 }
    account_name { 'Example Account' }
    email        { 'person@example.com' }
    person_name  { 'Example Person' }
    status       { 'pending' }

    trait :account do
      kind        { 'account_created' }
      email       { nil }
      person_name { nil }
    end
  end

  factory :'nchat/membership', aliases: %i[nchat_membership] do
    user { association :customer }
    organization
    state        { 'active' }
    started_at   { Time.current }
    ended_at     { nil }
  end

  factory :'nchat/profile', aliases: %i[nchat_profile] do
    user                   { association :customer }
    created_by_integration { false }
    deactivated_at         { nil }
  end
end
