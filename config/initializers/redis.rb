REDIS_POOL = ConnectionPool.new(size: 15, timeout: 3) do
  Redis.new(url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0"))
end
