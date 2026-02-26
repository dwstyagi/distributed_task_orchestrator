Rails.application.routes.draw do
  post "/jobs", to: "jobs#create"
  get  "/jobs/:id", to: "jobs#show"
  mount Sidekiq::Web => "/sidekiq"

  get "/health/detailed", to: "health#detailed"
end
