class CreateClientQuotas < ActiveRecord::Migration[8.1]
  def change
    create_table :client_quotas do |t|
      t.string :client_id, null: false
      t.integer :concurrency_limit, null: false, default: 5
      t.integer :max_jobs_per_minute, null: false, default: 100
      t.timestamps
    end

    add_index :client_quotas, :client_id, unique: true
  end
end
