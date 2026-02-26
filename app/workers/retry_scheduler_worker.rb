class RetrySchedulerWorker
  include Sidekiq::Worker
  sidekiq_options queue: :maintenance

  def perform
    Job.where(state: %w[failed stalled])
       .where("next_retry_at <= ?", Time.current)
       .where("attempts < max_retries")
       .find_each do |job|
      # Transition back to queued — the scheduler will pick it up
      # This goes through the normal queue, so it MUST re-acquire a concurrency slot
      job.transition_to!("queued")
    end
  end
end
