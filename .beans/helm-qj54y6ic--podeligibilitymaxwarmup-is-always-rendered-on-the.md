---
# helm-qj54y6ic
title: podEligibilityMaxWarmup is always rendered on the api-server and worker
status: accepted
type: decision
tags:
    - startup-boost
    - pod-eligibility
decided_at: 2026-12-18
refs:
    - linear:THO-626
    - code:charts/thoras/values.yaml
    - bean:helm-d5wj6s9w
    - pr:thoras-ai/helm-charts#1055
created_at: 2026-12-18T20:37:56Z
updated_at: 2026-12-18T20:37:56Z
---

## Context

The api-server and worker read `SERVICE_POD_ELIGIBILITY_MAX_WARMUP` (default 2h in the binaries). Until the startup boost release they applied it only with `SERVICE_POD_ELIGIBILITY_FROM_READY`, so the chart rendered it only with `thorasForecast.podEligibilityFromReady`. The startup boost release of the platform also applies it to pods still running with their CPU startup boost, in both eligibility modes (THO-626).

## Decision

- The chart always renders `SERVICE_POD_ELIGIBILITY_MAX_WARMUP` on the api-server and worker, from `thorasForecast.podEligibilityMaxWarmup` (default `"2h"`).
- Older images read it only with `podEligibilityFromReady`, so the render is safe before the platform release.

## Options considered

- Render it only with `podEligibilityFromReady` or `featureFlags.enableCpuStartupBoost`: a pod can carry the boost marker with neither flag set, left from before the flag was turned off or copied into a workload template, and the cap would then be ignored.
- Render it only when the value differs from `2h`: the default would hold but the pod spec would no longer show the cap in force.

## Consequences

- Every install's api-server and worker carry the variable; snapshot tests include it. Unlike helm-d5wj6s9w, this changes their pod templates for installs that never use the boost. An upgrade that also moves the image tag rolls them anyway; one that pins `thorasVersion` restarts them once for this.
- `"0"` disables the cap in both modes.
