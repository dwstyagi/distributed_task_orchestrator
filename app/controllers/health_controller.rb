class HealthController < ApplicationController
  SIDEKIQ_LATENCY_THRESHOLD = 15.0  # seconds

  def detailed
    checks = {
      database: check_database,
      redis: check_redis,
      sidekiq: check_sidekiq
    }

    overall = checks.values.all? { |c| c[:status] == "ok" } ? "healthy" : "degraded"
    status_code = overall == "healthy" ? 200 : 503

    render json: {
      status: overall,
      components: checks,
      timestamp: Time.current.iso8601
    }, status: status_code
  end

  private

  def check_database
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ActiveRecord::Base.connection.execute("SELECT 1")
    latency = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000).round(1)
    { status: "ok", latency_ms: latency }
  rescue => e
    { status: "error", message: e.message }
  end

  def check_redis
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    REDIS_POOL.with { |redis| redis.ping }
    latency = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000).round(1)
    { status: "ok", latency_ms: latency }
  rescue => e
    { status: "error", message: e.message }
  end

  def check_sidekiq
    queue = Sidekiq::Queue.new("default")
    latency = queue.latency  # seconds

    status = latency > SIDEKIQ_LATENCY_THRESHOLD ? "degraded" : "ok"
    {
      status: status,
      default_queue_latency_seconds: latency.round(2),
      threshold_seconds: SIDEKIQ_LATENCY_THRESHOLD
    }
  rescue => e
    { status: "error", message: e.message }
  end
end
