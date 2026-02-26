class ConcurrencyGuard
  # Lua script: atomically check capacity and add job
  ACQUIRE_SCRIPT = <<~LUA
    local key = KEYS[1]
    local job_id = ARGV[1]
    local limit = tonumber(ARGV[2])
    local now = tonumber(ARGV[3])

    local current = redis.call('ZCARD', key)
    if current < limit then
      redis.call('ZADD', key, now, job_id)
      return 1
    else
      return 0
    end
  LUA

  def self.acquire_slot(client_id, job_id)
    limit = ClientQuota.limit_for(client_id)  # Always fresh from DB

    result = REDIS_POOL.with do |redis|
      redis.eval(
        ACQUIRE_SCRIPT,
        keys: [ "concurrency:#{client_id}" ],
        argv: [ job_id.to_s, limit, Time.current.to_f ]
      )
    end

    result == 1
  end

  def self.release_slot(client_id, job_id)
    REDIS_POOL.with do |redis|
      redis.zrem("concurrency:#{client_id}", job_id.to_s)
    end
  end

  def self.current_usage(client_id)
    REDIS_POOL.with do |redis|
      redis.zcard("concurrency:#{client_id}")
    end
  end

  # SIGKILL recovery: reconcile Redis with DB truth
  def self.reconcile!(client_id)
    REDIS_POOL.with do |redis|
      job_ids = redis.zrange("concurrency:#{client_id}", 0, -1)
      return if job_ids.empty?

      # Find jobs that are no longer actually running
      still_running = Job.where(id: job_ids, state: "running").pluck(:id).map(&:to_s)
      stale_ids = job_ids - still_running

      stale_ids.each { |jid| redis.zrem("concurrency:#{client_id}", jid) }
    end
  end
end
