class JobsController < ApplicationController
  # POST /jobs
  def create
    # Rate limiting check
    unless RateLimiter.allow?(job_params[:client_id])
      return render json: { error: "Rate limit exceeded" }, status: :too_many_requests
    end

    # Auto-create quota if new client
    ClientQuota.find_or_create_by(client_id: job_params[:client_id])

    job = Job.create!(
      client_id: job_params[:client_id],
      priority:  job_params[:priority] || "medium",
      workload:  job_params[:workload],
      state:     "queued"
    )

    render json: {
      id: job.id,
      client_id: job.client_id,
      priority: job.priority,
      state: job.state,
      created_at: job.created_at
    }, status: :created
  end

  # GET /jobs/:id
  def show
    job = Job.find(params[:id])
    render json: job.as_json(
      only: [ :id, :client_id, :priority, :state, :workload,
             :attempts, :started_at, :completed_at, :error_message, :created_at ]
    )
  end

  private

  def job_params
    params.require(:job).permit(:client_id, :priority, :workload)
  end
end
