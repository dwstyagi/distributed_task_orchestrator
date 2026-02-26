class HeartbeatManager
  HEARTBEAT_INTERVAL = 20.seconds
  HEARTBEAT_TTL = 60.seconds

  # Called by the job executor in a background thread
  def self.pulse(job_id)
    REDIS_POOL.with do |redis|
      redis.set("heartbeat:#{job_id}", Time.current.to_f, ex: HEARTBEAT_TTL.to_i)
    end
    # Also update DB as fallback
    Job.where(id: job_id, state: "running")
       .update_all(last_heartbeat_at: Time.current)
  end

  # Check if a job is still alive
  def self.alive?(job_id)
    REDIS_POOL.with do |redis|
      redis.exists?("heartbeat:#{job_id}")
    end
  end
end
