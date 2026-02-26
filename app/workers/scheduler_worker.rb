class SchedulerWorker
  include Sidekiq::Worker
  sidekiq_options queue: :scheduler

  def perform
    pp "SchedulerWorker started at #{Time.current}"
    Scheduler.new.run
  end
end
