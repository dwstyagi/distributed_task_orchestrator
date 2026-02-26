class HeartbeatMonitorWorker
  include Sidekiq::Worker
  sidekiq_options queue: :maintenance

  def perform
    # Find all running jobs
    Job.where(state: "running").find_each do |job|
      next if HeartbeatManager.alive?(job.id)

      # No heartbeat — stall the job
      Rails.logger.warn("Job #{job.id} has no heartbeat — marking as stalled")
      success = job.transition_to!("stalled")
      ConcurrencyGuard.release_slot(job.client_id, job.id) if success

      # Attempt retry if eligible
      if success && job.reload.attempts < job.max_retries
        RetryScheduler.schedule(job)
      end
    end
  end
end
