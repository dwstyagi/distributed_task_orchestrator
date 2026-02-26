class RateLimiter
  def self.allow?(client_id)
    limit = ClientQuota.rate_limit_for(client_id)
    key = "rate_limit:#{client_id}:#{Time.current.strftime('%Y%m%d%H%M')}"

    count = REDIS_POOL.with do |redis|
      current = redis.incr(key)
      redis.expire(key, 120) if current == 1  # Set TTL on first increment
      current
    end

    count <= limit
  end
end
