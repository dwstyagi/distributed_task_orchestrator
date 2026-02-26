class CreateJobs < ActiveRecord::Migration[8.1]
  def change
    create_table :jobs do |t|
      t.string :client_id, null: false, index: true
      t.integer :priority, null: false, default: 1  # 0=low, 1=medium, 2=high
      t.string :workload, null: false
      t.string :state, null: false, default: "queued"
      t.integer :attempts, null: false, default: 0
      t.integer :max_retries, null: false, default: 3
      t.datetime :last_heartbeat_at
      t.datetime :started_at
      t.datetime :completed_at
      t.datetime :next_retry_at
      t.integer :lock_version, null: false, default: 0
      t.text :error_message
      t.timestamps
    end

    add_index :jobs, [ :state, :priority, :created_at ]       # scheduler queries
    add_index :jobs, [ :client_id, :state ]                   # concurrency checks
    add_index :jobs, [ :state, :next_retry_at ]               # retry picker
    add_index :jobs, [ :state, :last_heartbeat_at ]           # stall detection
  end
end
