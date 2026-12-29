# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class CreateNchatTables < ActiveRecord::Migration[8.1]
  def change
    create_table :nchat_events, id: :integer do |t|
      t.string     :kind, limit: 30, null: false
      t.integer    :account_id, null: true
      t.string     :account_name, limit: 255, null: true
      t.string     :email, limit: 255, null: true
      t.string     :person_name, limit: 255, null: true
      t.string     :status, limit: 20, null: false, default: 'pending'
      t.string     :reason, limit: 500, null: true
      t.integer    :attempts, null: false, default: 0
      t.references :user, null: true, type: :integer, foreign_key: { to_table: :users }
      t.references :decided_by, null: true, type: :integer, foreign_key: { to_table: :users }
      t.datetime   :decided_at, limit: 3, null: true

      t.timestamps limit: 3

      t.index %i[account_id email]
      t.index %i[status updated_at]
    end

    create_table :nchat_memberships, id: :integer do |t|
      t.references :user, null: false, type: :integer, foreign_key: { to_table: :users }
      t.references :organization, null: false, type: :integer, foreign_key: { to_table: :organizations }
      t.string     :state, limit: 10, null: false, default: 'active'
      t.datetime   :started_at, limit: 3, null: false
      t.datetime   :ended_at, limit: 3, null: true

      t.timestamps limit: 3

      t.index %i[user_id organization_id], unique: true
    end

    create_table :nchat_profiles, id: :integer do |t|
      t.references :user, null: false, type: :integer, foreign_key: { to_table: :users }, index: { unique: true }
      t.boolean    :created_by_integration, null: false, default: false
      t.datetime   :deactivated_at, limit: 3, null: true

      t.timestamps limit: 3
    end

    prepare_idcaixa
  end

  private

  # Where the field was created in the admin interface, the column already exists.
  def prepare_idcaixa
    if !column_exists?(:organizations, :idcaixa)
      add_column :organizations, :idcaixa, :string, limit: 30, null: true
      Organization.reset_column_information
    end

    add_index :organizations, :idcaixa if !index_exists?(:organizations, :idcaixa)
  end
end
