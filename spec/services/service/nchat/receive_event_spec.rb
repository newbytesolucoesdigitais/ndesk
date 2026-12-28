# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Service::Nchat::ReceiveEvent, performs_jobs: true do
  let(:account) { { 'id' => 122, 'name' => 'Example Account' } }
  let(:person)  { { 'id' => 7, 'name' => 'Maria Example', 'email' => 'maria@example.com' } }

  def store(payload)
    described_class.execute(payload:)
  end

  def account_payload(kind = 'account_created', **fields)
    account.merge('event' => kind, **fields.stringify_keys)
  end

  def person_payload(kind = 'account_user_created', account_fields: {}, person_fields: {})
    {
      'event'   => kind,
      'account' => account.merge(account_fields.stringify_keys),
      'user'    => person.merge(person_fields.stringify_keys),
      'role'    => 'agent',
    }
  end

  describe 'the fields of each event' do
    it 'keeps the ID and the name of a new account' do
      expect(store(account_payload('account_created', users: [person])))
        .to have_attributes(kind: 'account_created', status: 'pending', account_id: 122, account_name: 'Example Account', email: nil, person_name: nil)
    end

    it 'keeps only the ID of a deleted account' do
      expect(store(account_payload('account_deleted')))
        .to have_attributes(kind: 'account_deleted', status: 'pending', account_id: 122, account_name: nil, email: nil, person_name: nil)
    end

    it 'keeps account and person of an added person' do
      expect(store(person_payload))
        .to have_attributes(kind: 'account_user_created', status: 'pending', account_id: 122, account_name: 'Example Account', email: 'maria@example.com', person_name: 'Maria Example')
    end

    it 'keeps only the account ID and the email address of a removed person' do
      expect(store(person_payload('account_user_deleted')))
        .to have_attributes(kind: 'account_user_deleted', status: 'pending', account_id: 122, account_name: nil, email: 'maria@example.com', person_name: nil)
    end
  end

  describe 'normalization' do
    it 'strips and downcases the email address' do
      expect(store(person_payload(person_fields: { email: ' Maria@Exemplo.COM ' })).email).to eq('maria@exemplo.com')
    end

    it 'stores a punycode domain like the user would' do
      address = 'maria@xn--exmplo-cua.com'
      user    = create(:customer, email: address)

      expect(store(person_payload(person_fields: { email: address })).email).to eq(user.email)
    end

    it 'accepts the account ID as text' do
      expect(store(person_payload(account_fields: { id: '122' })))
        .to have_attributes(status: 'pending', account_id: 122)
    end

    it 'accepts the highest account ID of the column' do
      expect(store(account_payload(id: 2_147_483_647)).account_id).to eq(2_147_483_647)
    end

    it 'removes null characters and extra spaces from names' do
      event = store(person_payload(account_fields: { name: " Exa\u0000mple \n  Account " }, person_fields: { name: "Ma\u0000ria" }))

      expect(event).to have_attributes(account_name: 'Example Account', person_name: 'Maria')
    end

    it 'cuts names after 255 characters' do
      expect(store(account_payload(name: 'a' * 300)).account_name).to eq('a' * 255)
    end

    it 'ignores a name which is not a text' do
      expect(store(person_payload(account_fields: { name: 5 }, person_fields: { name: %w[Maria] })))
        .to have_attributes(status: 'pending', account_name: nil, person_name: nil)
    end
  end

  describe 'rejected events' do
    let(:account_reason) { 'The account ID is missing or invalid.' }
    let(:email_reason)   { 'The email address is missing or invalid.' }

    [nil, 0, -1, 'abc', '12a', ' 12', 1.5, true, [1], {}, 2_147_483_648, '2147483648'].each do |id|
      it "rejects the account ID #{id.inspect}", :aggregate_failures do
        expect { store(person_payload(account_fields: { id: })) }.not_to have_enqueued_job
        expect(Nchat::Event.last).to have_attributes(status: 'rejected', reason: account_reason, account_id: nil, email: 'maria@example.com')
      end
    end

    [
      [nil, nil],
      ['', nil],
      ['   ', nil],
      [{ 'a' => 'maria@example.com' }, nil],
      [5, nil],
      %w[x x],
      [' X@ ', 'x@'],
      ["Ma\u0000ria", 'maria'],
      ["ma\u0000ria@example.com", 'maria@example.com'],
      ['maria@xn--999999999.com', 'maria@xn--999999999.com'],
      ['maria@xn---y72wn20vkaj.com', 'maria@xn---y72wn20vkaj.com'],
      ['maria@xn--y-5fgnf5sq0f22tm8pd_.com', 'maria@xn--y-5fgnf5sq0f22tm8pd_.com'],
      ["#{'a' * 300}@example.com", 'a' * 255],
    ].each do |given, stored|
      it "rejects the email address #{given.inspect.truncate(40)}", :aggregate_failures do
        expect { store(person_payload(person_fields: { email: given })) }.not_to have_enqueued_job
        expect(Nchat::Event.last).to have_attributes(status: 'rejected', reason: email_reason, account_id: 122, email: stored)
      end
    end

    it 'names the account ID if both are missing' do
      expect(store(person_payload(account_fields: { id: nil }, person_fields: { email: nil })).reason).to eq(account_reason)
    end

    it 'rejects an account event without ID' do
      expect(store(account_payload('account_deleted', id: nil))).to have_attributes(status: 'rejected', reason: account_reason)
    end

    it 'rejects an account or person which is not an object', :aggregate_failures do
      expect(store(person_payload.merge('account' => 'x')).reason).to eq(account_reason)
      expect(store(person_payload.merge('user' => [person])).reason).to eq(email_reason)
    end
  end

  describe 'unknown events' do
    [{}, { 'event' => 'conversation_created' }, { 'event' => ['account_created'] }, { '_json' => [] }].each do |payload|
      it "raises for #{payload.inspect} and stores nothing", :aggregate_failures do
        expect { store(payload) }.to raise_error(Exceptions::UnprocessableContent, 'Unknown event.')
        expect(Nchat::Event.count).to eq(0)
      end
    end
  end

  describe 'job' do
    it 'is enqueued for a pending event' do
      expect { store(person_payload) }.to have_enqueued_job(NchatEventJob).exactly(:once)
    end

    it 'gets the ID of the stored event' do
      event = store(person_payload)

      expect(NchatEventJob).to have_been_enqueued.with(event.id)
    end

    it 'only logs an error of the queue', :aggregate_failures do
      allow(NchatEventJob).to receive(:perform_later).and_raise('Boom')
      allow(Rails.logger).to receive(:error)

      expect(store(person_payload)).to have_attributes(status: 'pending', persisted?: true)
      expect(Rails.logger).to have_received(:error).with(have_attributes(message: 'Boom'))
    end
  end
end
