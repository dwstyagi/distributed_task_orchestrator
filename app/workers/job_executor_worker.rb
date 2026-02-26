class JobExecutorWorker
  include Sidekiq::Worker

  def perform(job_id)
    job = Job.find_by(id: job_id)
    return unless job&.state == "running"

    # Start heartbeat thread
    heartbeat_thread = start_heartbeat(job_id)

    begin
      execute_workload(job)
      complete_job(job)
    rescue => e
      fail_job(job, e.message)
    ensure
      heartbeat_thread&.kill
    end
  end

  private

  def start_heartbeat(job_id)
    Thread.new do
      loop do
        HeartbeatManager.pulse(job_id)
        sleep HeartbeatManager::HEARTBEAT_INTERVAL
      rescue => e
        Rails.logger.warn("Heartbeat error for job #{job_id}: #{e.message}")
      end
    end
  end

  def execute_workload(job)
    # Simulate task execution (2-30 seconds)
    duration = case job.workload
    when "fast_task" then 2
    when "slow_task" then 15
    else rand(2..10)
    end
    sleep(duration)
  end

  def complete_job(job)
    success = job.transition_to!("completed", completed_at: Time.current)
    ConcurrencyGuard.release_slot(job.client_id, job.id) if success
  end

  def fail_job(job, error_message)
    attrs = { error_message: error_message, attempts: job.attempts + 1 }
    success = job.transition_to!("failed", attrs)
    ConcurrencyGuard.release_slot(job.client_id, job.id) if success
    RetryScheduler.schedule(job) if success && job.reload.attempts < job.max_retries
  end
end
