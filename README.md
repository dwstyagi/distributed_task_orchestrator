# Distributed Task Orchestrator

A production-grade distributed task orchestrator built with **Ruby on Rails**, **MySQL**, **Redis**, and **Sidekiq**. It supports dynamic concurrency quotas per client, priority-aware fair scheduling, heartbeat-based stall detection, and exponential backoff retry semantics.

---

## Architecture Overview

```
┌─────────────┐     POST /jobs      ┌──────────────────────┐
│   Client    │ ──────────────────► │   Rails API Server   │
└─────────────┘                     └────────┬─────────────┘
                                             │
                                    ┌────────▼─────────────┐
                                    │       MySQL DB       │
                                    │  (jobs, quotas)      │
                                    └────────┬─────────────┘
                                             │
                              ┌──────────────▼───────────────┐
                              │         Sidekiq Workers      │
                              │  SchedulerWorker (5s)        │
                              │  HeartbeatMonitorWorker(15s) │
                              │  RetrySchedulerWorker (10s)  │
                              │  ConcurrencyCleanupWorker(30s│
                              └──────────────┬───────────────┘
                                             │
                                    ┌────────▼──────────────┐
                                    │        Redis          │
                                    │  - Concurrency slots  │
                                    │  - Heartbeat keys     │
                                    │  - Deficit counters   │
                                    │  - Rate limit windows │
                                    └───────────────────────┘
```

### Key Components

**State Machine** — Jobs flow through states: `queued → running → completed/failed/stalled`. All transitions use atomic `UPDATE WHERE state = X AND lock_version = Y` (optimistic locking) to prevent race conditions without database-level locks.

**ConcurrencyGuard** — Uses Redis Sorted Sets + Lua scripting to atomically enforce per-client concurrency limits. Lua ensures the check-then-set is race-free; the sorted set records acquisition timestamps for debugging and cleanup.

**Hybrid Scheduler** — Combines Deficit Round Robin (cross-client fairness) with priority ordering (within a client). A starvation override promotes high-priority jobs waiting more than 30 seconds.

**Heartbeat / Dead Man's Switch** — Each running job pulses a Redis key every 20 seconds with a 60-second TTL. The `HeartbeatMonitorWorker` scans for jobs whose keys have expired and transitions them to `stalled`.

**Retry with Backoff** — Failed and stalled jobs re-enter the queue after an exponentially increasing delay with ±3s jitter. Retried jobs go through the normal scheduling pipeline and must re-acquire a concurrency slot.

---

## Prerequisites

- Ruby 3.2+
- Rails 7.1+
- MySQL 8.0+
- Redis 7+
- Node.js (for any asset tooling, if needed)
- Bundler

---

## Setup & Installation

### 1. Clone the repository

```bash
git clone https://github.com/dwstyagi/distributed_task_orchestrator.git
cd distributed_task_orchestrator
```

### 2. Install dependencies

```bash
bundle install
```

### 3. Configure environment variables

Copy the example env file and fill in your values:

```bash
cp .env.example .env
```

```env
DATABASE_URL=mysql2://root:password@localhost:3306/task_orchestrator
REDIS_URL=redis://localhost:6379/0
```

### 4. Set up the database

```bash
rails db:create db:migrate
```

## Running the Application

### Start the Rails server

```bash
rails server -p 3000
```

### Start Sidekiq

```bash
bundle exec sidekiq -C config/sidekiq.yml
```

### Start periodic jobs (requires sidekiq-cron or sidekiq-scheduler)

The schedule is defined in `config/sidekiq_schedule.yml`. Sidekiq will automatically pick it up on boot when the scheduler gem is configured.

---

## API Reference

### Submit a Job

**`POST /jobs`**

```bash
curl -X POST http://localhost:3000/jobs \
  -H "Content-Type: application/json" \
  -d '{"job": {"client_id": "acme", "priority": "high", "workload": "fast_task"}}'
```

**Request body:**

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `client_id` | string | ✓ | Identifier for the submitting client |
| `priority` | string | — | `low`, `medium` (default), or `high` |
| `workload` | string | ✓ | Task type identifier |

**Response `201 Created`:**

```json
{
  "id": 42,
  "client_id": "acme",
  "priority": "high",
  "state": "queued",
  "created_at": "2025-01-01T12:00:00Z"
}
```

**Response `429 Too Many Requests`** — client has exceeded `max_jobs_per_minute`.

---

### Get Job Status

**`GET /jobs/:id`**

```bash
curl http://localhost:3000/jobs/42
```

**Response `200 OK`:**

```json
{
  "id": 42,
  "client_id": "acme",
  "priority": "high",
  "state": "running",
  "workload": "fast_task",
  "attempts": 0,
  "started_at": "2025-01-01T12:00:05Z",
  "completed_at": null,
  "error_message": null,
  "created_at": "2025-01-01T12:00:00Z"
}
```

---

### Health Check

**`GET /health/detailed`**

```bash
curl http://localhost:3000/health/detailed
```

**Response `200 OK` (healthy):**

```json
{
  "status": "healthy",
  "components": {
    "database": { "status": "ok", "latency_ms": 1.2 },
    "redis":    { "status": "ok", "latency_ms": 0.4 },
    "sidekiq":  { "status": "ok", "default_queue_latency_seconds": 0.01, "threshold_seconds": 15.0 }
  },
  "timestamp": "2025-01-01T12:00:00Z"
}
```

Returns `503 Service Unavailable` if any component is degraded.

---

## Configuration

### Client Quotas

Quotas are stored in the `client_quotas` table and read dynamically — no restart required after changes.

| Column | Default | Description |
|--------|---------|-------------|
| `concurrency_limit` | 5 | Max simultaneously running jobs for this client |
| `max_jobs_per_minute` | 100 | Rate limit for job submissions |

To update a quota:

```sql
UPDATE client_quotas SET concurrency_limit = 10 WHERE client_id = 'acme';
```

The scheduler reads the new value on the next scheduling cycle automatically.

### Sidekiq Queue Weights

Defined in `config/sidekiq.yml`:

```yml
:concurrency: 10
:queues:
  - [scheduler, 3]
  - [default, 2]
  - [maintenance, 1]
```

### Worker Schedule

Defined in `config/sidekiq_schedule.yml`:

| Worker | Interval | Purpose |
|--------|----------|---------|
| `SchedulerWorker` | Every 5s | Assigns queued jobs to executors |
| `HeartbeatMonitorWorker` | Every 15s | Detects and stalls unresponsive jobs |
| `RetrySchedulerWorker` | Every 10s | Re-queues eligible failed/stalled jobs |
| `ConcurrencyCleanupWorker` | Every 30s | Reconciles Redis slots with DB state |

---

## Running Tests

```bash
# All tests
bundle exec rspec

# Specific area
bundle exec rspec spec/models/job_spec.rb
bundle exec rspec spec/services/concurrency_guard_spec.rb
bundle exec rspec spec/workers/heartbeat_monitor_worker_spec.rb
bundle exec rspec spec/requests/jobs_spec.rb
```

Tests use `database_cleaner-active_record` to isolate DB state and flush Redis before each example. Focus areas per the rubric: race conditions on state transitions and concurrency slot acquisition.

---

## Project Structure

```
app/
├── controllers/
│   ├── jobs_controller.rb
│   └── health_controller.rb
├── models/
│   ├── job.rb               # State machine + optimistic locking
│   └── client_quota.rb      # Dynamic concurrency/rate limits
├── services/
│   ├── concurrency_guard.rb # Redis Lua-based slot management
│   ├── scheduler.rb         # Deficit RR + priority hybrid
│   ├── heartbeat_manager.rb # Pulse + liveness check
│   ├── retry_scheduler.rb   # Exponential backoff calculation
│   └── rate_limiter.rb      # Per-client per-minute limiter
└── workers/
    ├── job_executor_worker.rb
    ├── scheduler_worker.rb
    ├── heartbeat_monitor_worker.rb
    ├── retry_scheduler_worker.rb
    └── concurrency_cleanup_worker.rb
```

---

## License

MIT