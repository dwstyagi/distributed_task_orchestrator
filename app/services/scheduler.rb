class Scheduler
  DEFICIT_KEY = "scheduler:deficit"
  STARVATION_THRESHOLD = 30.seconds

  def run
    schedule_starved_jobs    # Step 1: emergency high-priority jobs
    schedule_fair_jobs       # Step 2: deficit-based fair scheduling
  end

  private

  # Emergency: high-priority jobs starving for > 30 seconds
  def schedule_starved_jobs
    Job.where(state: "queued", priority: :high)
       .where("created_at < ?", STARVATION_THRESHOLD.ago)
       .order(created_at: :asc)
       .limit(10)
       .each { |job| attempt_start(job) }
  end

  # Fair scheduling with deficit round-robin
  def schedule_fair_jobs
    clients_with_queued_jobs = Job.where(state: "queued")
                                  .distinct
                                  .pluck(:client_id)
    return if clients_with_queued_jobs.empty?

    # Sort clients by deficit (highest deficit = most underserved = goes first)
    sorted_clients = sort_by_deficit(clients_with_queued_jobs)

    sorted_clients.each do |client_id|
      # Check concurrency before even querying for jobs
      limit = ClientQuota.limit_for(client_id)
      current = ConcurrencyGuard.current_usage(client_id)
      next if current >= limit

      slots_available = limit - current

      # Pick highest-priority queued jobs for this client
      jobs = Job.where(client_id: client_id, state: "queued")
                .order(priority: :desc, created_at: :asc)
                .limit(slots_available)

      jobs.each do |job|
        if attempt_start(job)
          increment_deficit(client_id)  # Client was served, reduce future priority
        end
      end
    end
  end

  def attempt_start(job)
    return false unless ConcurrencyGuard.acquire_slot(job.client_id, job.id)

    success = job.transition_to!("running",
      started_at: Time.current,
      last_heartbeat_at: Time.current
    )

    unless success
      ConcurrencyGuard.release_slot(job.client_id, job.id)
      return false
    end

    # Enqueue the actual execution
    JobExecutorWorker.perform_async(job.id)
    true
  end

  def sort_by_deficit(client_ids)
    deficits = REDIS_POOL.with do |redis|
      scores = redis.hmget(DEFICIT_KEY, *client_ids)
      client_ids.zip(scores.map { |s| s.to_i })
    end
    # Lowest deficit (least served) comes first
    deficits.sort_by(&:last).map(&:first)
  end

  def increment_deficit(client_id)
    REDIS_POOL.with { |redis| redis.hincrby(DEFICIT_KEY, client_id, 1) }
  end
end
