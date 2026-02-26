# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_02_24_004533) do
  create_table "client_quotas", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "client_id", null: false
    t.integer "concurrency_limit", default: 5, null: false
    t.datetime "created_at", null: false
    t.integer "max_jobs_per_minute", default: 100, null: false
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_client_quotas_on_client_id", unique: true
  end

  create_table "jobs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.integer "attempts", default: 0, null: false
    t.string "client_id", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.datetime "last_heartbeat_at"
    t.integer "lock_version", default: 0, null: false
    t.integer "max_retries", default: 3, null: false
    t.datetime "next_retry_at"
    t.integer "priority", default: 1, null: false
    t.datetime "started_at"
    t.string "state", default: "queued", null: false
    t.datetime "updated_at", null: false
    t.string "workload", null: false
    t.index ["client_id", "state"], name: "index_jobs_on_client_id_and_state"
    t.index ["client_id"], name: "index_jobs_on_client_id"
    t.index ["state", "last_heartbeat_at"], name: "index_jobs_on_state_and_last_heartbeat_at"
    t.index ["state", "next_retry_at"], name: "index_jobs_on_state_and_next_retry_at"
    t.index ["state", "priority", "created_at"], name: "index_jobs_on_state_and_priority_and_created_at"
  end
end
