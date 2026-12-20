---
# helm-kqhg8dlm
title: 'Pace metric collection by default: 75 workers and a 0.85 pool gate'
status: accepted
type: decision
tags:
    - chart
    - worker
    - metric-collection
    - database
decided_at: 2026-12-20
refs:
    - linear:THO-904
    - linear:THO-312
    - linear:THO-315
    - linear:THO-310
    - code:charts/thoras/values.yaml
    - code:charts/thoras/templates/worker/deployment.yaml
    - doc:charts/thoras/README.md
created_at: 2026-12-20T19:45:27Z
updated_at: 2026-12-20T19:45:27Z
---

## Context
The worker enqueues one `metric_collection` River job per AST every minute. With the chart's previous defaults, 100 concurrent collectors per worker replica share a 20-connection pool and nothing throttles them. On a cluster with about 6,800 ASTs, that saturated the pool on every cycle and the database health checks failed, restarting pods. On a cluster with about 1,000 ASTs it shows as 1–2 second stalls in the worker during each collection burst: 37% of pool acquires found the pool empty, and writes with short deadlines, such as actuation events, occasionally time out waiting for a connection.

`metricCollectionMaxWorkers` (THO-312) and `metricCollectionPoolThreshold` (THO-315) were added as opt-in values. 75 workers with a 0.85 threshold, at the chart-default pool size of 20, was validated on a 1,000-AST cluster and on a 6,000-AST test cluster with no failed jobs and pool waits down about 98% (THO-310).

## Decision
- `metricCollectionMaxWorkers` defaults to 75 and `metricCollectionPoolThreshold` to `"0.85"`.
- The template fallbacks match, so a release whose stored values predate these keys renders 75 and 0.85.
- An explicit `0` for the threshold still turns the gate off. The template checks for a missing value instead of using `default`, which would replace 0.

## Consequences
- A worker replica keeps every AST collected each minute up to about 75 × 60 s ÷ the per-AST collection time: roughly 2,800–5,000 ASTs at the 0.9–1.6 s seen on the 1,000- and 6,000-AST clusters. Larger clusters get metrics less often unless they add worker replicas or raise the value. At that size the pool was already saturated at 100.
- While a worker's pool is at least 85% acquired, collection jobs wait, polling every 100 ms until the job's own timeout, and other database work in that process gets the connections. The check reads pool stats and reserves nothing, so brief spikes above the threshold still happen.
- `helm upgrade --reuse-values` from chart 5.16.0–5.24.0 keeps 100 and 0, because Helm reuses the previous chart's coalesced defaults. `helm upgrade` without `--reuse-values`, or with `--reset-then-reuse-values`, takes the new defaults. Setting 100 and `"0"` restores the old behaviour.

## Options considered
- Keep the old defaults and recommend the values for large clusters only. Rejected: clusters with about 1,000 ASTs already show pool contention, and an opt-in has to be noticed before it helps.
- Raise `maxConns` instead. Rejected: it adds load on the database instead of pacing collection, and the validation showed it isn't needed at the chart-default pool size.
- A lower threshold (0.75). Rejected: on the 1,000-AST cluster it gave the same reduction in contention as 0.85, with more gate waits.
