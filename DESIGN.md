# DESIGN.md — Distributed Task Orchestrator

## 1. System Overview

This system is a multi-tenant distributed task queue with four guarantees:

- **Isolation**: each client has independently configurable concurrency and rate limits
- **Fairness**: no single client can starve others, even if they flood the queue
- **Resilience**: worker crashes, process kills, and infrastructure failures are self-healing
- **Consistency**: concurrent workers racing over the same job will not double-execute or double-complete it

The stack is Rails + MySQL (durable state) + Redis (ephemeral coordination) + Sidekiq (worker execution). MySQL is the source of truth; Redis is a fast coordination layer. If Redis data is lost, a reconciliation pass restores consistency from MySQL within one cleanup cycle (~30 seconds).

---

## 2. Core Design Decisions

### Why MySQL over a dedicated queue (e.g., SQS, RabbitMQ)?

The job records need rich queryable state (priority, client, attempts, timestamps). A relational DB lets the scheduler run complex `ORDER BY priority DESC, created_at ASC WHERE state = 'queued'` queries with proper indexes. It also means job visibility, history, and retry logic are first-class SQL — no separate audit log required.

The tradeoff is polling latency (~5 seconds). For this use case that's acceptable. A message broker would offer sub-second dispatch but at the cost of query flexibility.

### Why Redis for coordination instead of MySQL locks?

MySQL advisory locks or `SELECT FOR UPDATE` under high concurrency cause lock contention and connection saturation. Redis is single-threaded and sub-millisecond, making it ideal for the hot path: slot acquisition, heartbeat pulsing, rate limiting, and scheduling counters. The data is ephemeral by design and recoverable from MySQL.

### Why optimistic locking over pessimistic locking?

`SELECT FOR UPDATE` locks a row while the worker thinks. Under a slow network or GC pause, this holds the lock open and blocks other workers. Optimistic locking (`UPDATE WHERE state = X AND lock_version = Y`) is lock-free. Each worker attempts the transition; at most one succeeds. Losers see `updated_rows == 0` and simply back off. This scales linearly with worker count.

---

## 3. State Machine & Concurrency Safety

### State diagram

```
                    ┌──────────┐
                    │  queued  │◄───────────────────┐
                    └────┬─────┘                    │
                         │ (scheduler acquires slot)│
                         ▼                          │
                    ┌──────────┐                    │
               ┌────│ running  │────┐               │
               │    └────┬─────┘    │               │
               │ (fail)  │(complete)│ (stall)       │
               ▼         ▼          ▼               │
          ┌────────┐ ┌────────┐ ┌────────┐          │
          │ failed │ │ done   │ │stalled │          │
          └───┬────┘ └────────┘ └───┬────┘          │
              │                     │               │
              └─────────────────────┘               │
                   (retry if attempts < max)        │
                         └──────────────────────────┘
```

### Atomic transitions

Every state transition uses a single `UPDATE` statement with a compound `WHERE` clause:

```sql
UPDATE jobs
SET state = 'running', lock_version = lock_version + 1, started_at = NOW()
WHERE id = ? AND state = 'queued' AND lock_version = ?
```

If two Sidekiq workers race to start the same job, exactly one will match the `WHERE` clause. The other sees `affected_rows = 0` and backs off — no double execution, no locking required.

### Why not AASM or state_machines gem?

Those gems add callbacks and validations but do not provide distributed atomic transitions out of the box. They default to `find → mutate → save`, which is a read-modify-write cycle that is not race-safe across multiple processes. Hand-rolling ~20 lines of `UPDATE WHERE` gives the same interface with guaranteed atomicity.

---

## 4. Concurrency Guard

### Data structure

```
Redis Sorted Set
Key:    concurrency:{client_id}
Member: job_id (string)
Score:  Unix timestamp of slot acquisition
```

### Atomic slot acquisition via Lua

Redis is single-threaded but `ZCARD` + `ZADD` as two separate commands would still have a race: two workers could both observe `count < limit` and both add. A Lua script executes as a single atomic unit inside Redis:

```lua
local current = redis.call('ZCARD', key)
if current < limit then
  redis.call('ZADD', key, now, job_id)
  return 1
else
  return 0
end
```

This is the only correct way to do conditional-add in Redis without Redlock or transactions.

### Dynamic limit enforcement

The Lua script reads `ClientQuota.limit_for(client_id)` from MySQL on every invocation. If an operator lowers a client's limit from 10 to 3 while 7 jobs are running, the guard will refuse new slots until the count naturally drops below 3. No deployment or restart required.

### SIGKILL recovery

If a Sidekiq process is killed with `SIGKILL` (not `SIGTERM`), the `ensure` block in `JobExecutorWorker` never runs — the Redis slot is never released. The `ConcurrencyCleanupWorker` runs every 30 seconds and calls `ConcurrencyGuard.reconcile!` per client, which cross-references the sorted set members against jobs that are actually in `state = 'running'`. Any member whose DB state is not `running` is removed from the set.

---

## 5. Hybrid Scheduler: Priority + Fairness

### The problem with pure priority scheduling

If client A submits 10,000 high-priority jobs, a naive priority scheduler will serve all of them before ever touching client B's jobs. This is unacceptable in a multi-tenant system.

### Deficit Round Robin

Each client has a deficit counter in Redis (a hash field in `scheduler:deficit`). When a client's job is scheduled, its counter increments. When selecting which client to serve next, clients are sorted by counter ascending — least-served clients go first.

This is analogous to Deficit Round Robin in network scheduling: every client gets a fair share of execution bandwidth regardless of queue depth.

### Within-client priority

Once a client is selected for scheduling, its queued jobs are sorted by `priority DESC, created_at ASC`. High-priority jobs go first; within the same priority, FIFO ordering applies.

### Starvation override

A high-priority job waiting more than 30 seconds bypasses the fairness logic entirely and is scheduled immediately. This is the escape hatch for genuinely urgent work that would otherwise be delayed by a saturated client.

### Full scheduling cycle (every 5 seconds)

1. Find high-priority jobs older than 30 seconds → schedule immediately (emergency override)
2. Find all clients with queued jobs
3. Sort clients by deficit counter ascending (least served first)
4. For each client, check available concurrency slots
5. Pick top jobs by priority/FIFO, attempt slot acquisition + state transition
6. Increment deficit for each successfully started job

---

## 6. Dead Man's Switch (Heartbeat)

### Why heartbeat instead of job timeout?

A fixed timeout (e.g., "kill after 5 minutes") is fragile. A slow job doing legitimate work, a GC pause, or a particularly large payload could all exceed it. A heartbeat is a liveness signal: "I am still here and making progress." It separates *liveness* from *duration*.

### Implementation

Each running job's executor spawns a background thread that calls `HeartbeatManager.pulse(job_id)` every 20 seconds. This writes a Redis key `heartbeat:{job_id}` with a 60-second TTL. If the thread dies or the process is killed, the key expires naturally.

The `HeartbeatMonitorWorker` runs every 15 seconds and scans all `state = 'running'` jobs. For each one, it checks `HeartbeatManager.alive?(job_id)` (i.e., does the Redis key exist). If not, it transitions the job to `stalled`.

### Split-brain protection

If two monitor workers run simultaneously and both detect the same stalled job, only one transition can succeed. The `UPDATE WHERE state = 'running'` clause ensures idempotency — the second worker gets `updated_rows = 0` and does nothing.

### Frozen worker scenario

If a worker freezes for 2 minutes (e.g., stop-the-world GC), the heartbeat key expires after 60 seconds. The monitor marks the job `stalled` and a retry is scheduled. When the frozen worker wakes up and tries to call `transition_to!("completed")`, the `WHERE state = 'running'` clause no longer matches (state is now `stalled`), so the update returns 0 and the worker exits cleanly. No double-completion, no duplicate side effects.

---

## 7. Retry Semantics

### At-least-once, not exactly-once

Exactly-once delivery is provably impossible across a distributed system with network partitions (related to the Two Generals Problem). We guarantee at-least-once and design job execution to be idempotent.

For the simulated workload this is trivial. For real workloads, the `job.id` serves as a natural idempotency key (`find_or_create_by(idempotency_key: "job-#{job.id}")`).

### Exponential backoff with jitter

```
delay = (5 * 2^attempt) ± 3 seconds

Attempt 0 → 5 ± 3 seconds
Attempt 1 → 10 ± 3 seconds
Attempt 2 → 20 ± 3 seconds
Attempt 3 → 40 ± 3 seconds
```

The ±3s jitter prevents thundering herd: if 50 jobs fail simultaneously, they don't all retry at the same instant and overwhelm the system.

### Retries re-enter the normal queue

Retried jobs transition back to `queued` and go through the standard scheduler pipeline. They must re-acquire a concurrency slot. This is a critical design choice — it prevents a cascade of retries from bypassing quotas and swamping a client's execution capacity.

---

## 8. Scaling to 100k Jobs/Hour

100k/hour = ~28 jobs/second. The current single-node setup handles this comfortably, but here's how to scale further.

### Database

**Partition the jobs table by state.** Nearly all hot queries filter by `state IN ('queued', 'running')`. Partitioning keeps these partitions small and fast even as the total row count grows into tens of millions. Completed/failed jobs accumulate in cold partitions that rarely need indexing.

**Archive old jobs.** Move completed/failed jobs older than 30 days to an archive table or data warehouse. The hot table stays small.

**Read replicas.** The health endpoint, job status queries, and scheduler's `pluck(:client_id)` can read from a replica. Only writes (transitions, inserts) hit the primary.

### Redis

**Shard concurrency keys by client.** Each `concurrency:{client_id}` key is independent, so consistent hashing routes each client to a dedicated Redis shard. No cross-shard coordination needed.

**Redis Cluster** for the heartbeat namespace and rate limiter namespace. These are also per-key independent.

### Scheduler

**Single leader, many executors.** Run exactly one `SchedulerWorker` instance (or use leader election via Sidekiq's `unique` middleware). The scheduler only assigns job IDs; it does no heavy lifting. The actual execution (`JobExecutorWorker`) is stateless and scales horizontally — add more Sidekiq workers as needed.

**Batch scheduling.** Instead of one job per loop iteration, the scheduler picks 50 candidates at once, reducing DB round-trips by 50x.

### Worker pool

Increase `concurrency` in `sidekiq.yml` and add more Sidekiq processes. Each process is stateless. At 28 jobs/second with average job duration of 5 seconds, steady-state concurrency is ~140 — achievable with 2-3 Sidekiq processes at concurrency 50-75.

---

## 9. Failure Modes & Recovery

| Scenario | Immediate Impact | Recovery Mechanism | Recovery Time |
|----------|-----------------|-------------------|---------------|
| **Redis `FLUSHALL`** | All concurrency slots, heartbeat keys, deficit counters lost | `ConcurrencyCleanupWorker` reconciles slots from DB. `HeartbeatMonitorWorker` stalls jobs with no heartbeat key after 60s. Scheduler re-reads quotas from DB. | < 60 seconds |
| **SIGKILL on worker** | Redis slot never released; job stays `running` in DB | `ConcurrencyCleanupWorker` detects DB/Redis mismatch and removes stale slot. `HeartbeatMonitorWorker` stalls the job after heartbeat TTL expires. | < 90 seconds |
| **Split-brain stall** | Two monitors try to stall the same job | Atomic `UPDATE WHERE state = 'running'` — exactly one succeeds. Loser gets `updated_rows = 0` and exits. | Instant |
| **Frozen worker (long GC)** | Heartbeat pauses; monitor marks job as `stalled` | When worker wakes, its `transition_to!("completed")` fails (state != `running`). Job re-queued for retry via normal path. | < 60s to detect + retry delay |
| **MySQL primary down** | All writes fail; API returns 500; workers stall | Health endpoint returns 503. Sidekiq retries built-in. Once DB recovers, system self-heals from its last consistent state. | Depends on DB recovery |
| **Scheduler crash** | No new jobs dispatched; queue grows | Sidekiq auto-restarts the worker. Queue drains within one scheduler cycle (~5s) once restarted. | < 30 seconds |
| **Rate limiter key missing** | Rate limiting degrades to always-allow for that window | Redis TTL on rate limit keys means worst case is one permissive window (1 minute). Acceptable for a soft quota. | 1 minute max |

---

## 10. Abuse Protection

### Per-client rate limiting

The `RateLimiter` service counts job submissions per client per minute using a Redis counter with a sliding window key (`rate_limit:{client_id}:{YYYYMMDDHHMM}`). Exceeding `max_jobs_per_minute` (default 100, configurable) returns HTTP 429 immediately — the job is never created.

### Per-client concurrency quotas

The `ConcurrencyGuard` enforces a hard cap on simultaneously running jobs per client. Even if a client submits thousands of jobs, only `concurrency_limit` will execute at a time. The rest wait in the queue.

### Deficit-based fairness

Even if a client has 10,000 queued jobs, the scheduler's deficit counter ensures other clients continue to receive service. The flood client's deficit grows with every scheduled job, pushing it lower in the scheduling priority until other clients catch up.

### Queue depth cap (extension)

An optional hard cap on queued jobs per client (e.g., 10,000) can be added to the `create` action with a single `COUNT` query. Submissions beyond the cap are rejected with 429 before consuming any resources.

---