# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe CreateNchatTables, db_strategy: :reset, type: :db_migration do
  def idcaixa
    ActiveRecord::Base.connection.columns(:organizations).find { |column| column.name == 'idcaixa' }
  end

  before do
    suppress_messages do
      %i[nchat_events nchat_memberships nchat_profiles].each { |table| drop_table table }
      remove_column :organizations, :idcaixa
    end
  end

  it 'creates the tables' do
    migrate

    expect(tables).to include('nchat_events', 'nchat_memberships', 'nchat_profiles')
  end

  it 'creates idcaixa as a string of 30 when it is missing' do
    migrate

    expect(idcaixa).to have_attributes(type: :string, limit: 30)
  end

  it 'does not touch an idcaixa which already exists' do
    suppress_messages { add_column :organizations, :idcaixa, :integer }

    migrate

    expect(idcaixa).to have_attributes(type: :integer)
  end

  it 'indexes an idcaixa which already exists' do
    suppress_messages { add_column :organizations, :idcaixa, :string }

    migrate

    expect(index_exists?(:organizations, :idcaixa)).to be(true)
  end

  it 'indexes a new idcaixa' do
    migrate

    expect(index_exists?(:organizations, :idcaixa)).to be(true)
  end
end
