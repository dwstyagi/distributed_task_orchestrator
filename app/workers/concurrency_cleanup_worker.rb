class ConcurrencyCleanupWorker
  include Sidekiq::Worker
  sidekiq_options queue: :maintenance

  def perform
    # Get all active concurrency keys
    REDIS_POOL.with do |redis|
      keys = redis.keys("concurrency:*")  # In production, use SCAN
      keys.each do |key|
        client_id = key.sub("concurrency:", "")
        ConcurrencyGuard.reconcile!(client_id)
      end
    end
  end
end
