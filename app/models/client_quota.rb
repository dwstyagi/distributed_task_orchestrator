class ClientQuota < ApplicationRecord
  self.table_name = "client_quotas"

  validates :client_id, presence: true, uniqueness: true
  validates :concurrency_limit, numericality: { greater_than: 0 }
  validates :max_jobs_per_minute, numericality: { greater_than: 0 }

  # Always read fresh from DB — supports dynamic updates without restart
  def self.limit_for(client_id)
    find_by(client_id: client_id)&.concurrency_limit || 5  # default
  end

  def self.rate_limit_for(client_id)
    find_by(client_id: client_id)&.max_jobs_per_minute || 100
  end
end
