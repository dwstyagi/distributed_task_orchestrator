class Job < ApplicationRecord
  # Enums
  enum :priority, { low: 0, medium: 1, high: 2 }, validate: true
  # Validations
  validates :client_id, presence: true
  validates :workload, presence: true
  validates :state, inclusion: { in: %w[queued running completed failed stalled] }

  # Valid state transitions
  VALID_TRANSITIONS = {
    "queued"  => %w[running],
    "running" => %w[completed failed stalled],
    "stalled" => %w[queued],       # for retry
    "failed"  => %w[queued]       # for retry
  }.freeze

  # Atomic state transition using DB-level compare-and-swap
  # Returns true if transition succeeded, false if another process won the race
  def transition_to!(new_state, attrs = {})
    unless VALID_TRANSITIONS[state]&.include?(new_state)
      raise InvalidTransitionError, "Cannot transition from #{state} to #{new_state}"
    end

    updated = self.class.where(id: id, state: state, lock_version: lock_version)
                        .update_all(
                          { state: new_state, lock_version: lock_version + 1 }
                            .merge(attrs)
                        )

    if updated == 1
      reload  # sync in-memory state with DB
      true
    else
      false   # lost the race — another process transitioned first
    end
  end

  class InvalidTransitionError < StandardError; end
end
