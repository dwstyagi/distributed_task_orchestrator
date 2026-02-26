class RetryScheduler
  BASE_DELAY = 5  # seconds

  def self.schedule(job)
    delay = backoff_delay(job.attempts)
    retry_at = Time.current + delay

    job.update_columns(next_retry_at: retry_at)
    Rails.logger.info("Job #{job.id} scheduled for retry at #{retry_at} (attempt #{job.attempts})")
  end

  def self.backoff_delay(attempt)
    # Exponential: 5s, 10s, 20s, 40s, ...
    # Jitter: ±3 seconds to prevent thundering herd
    (BASE_DELAY * (2 ** attempt)) + rand(-3..3)
  end
end
