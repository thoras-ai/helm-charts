---
# helm-n9x2bfkq
title: One chart flag, featureFlags.enableGpuPoolsPreview, for the GPU pools views
status: accepted
type: decision
tags:
    - gpu
    - feature-flag
decided_at: 2026-12-19
refs:
    - linear:THO-900
    - code:charts/thoras/values.yaml
    - code:charts/thoras/templates/_config-data.tpl
created_at: 2026-12-19T06:41:15Z
updated_at: 2026-12-19T06:41:15Z
---

## Context

THO-900 adds GPU Pools to the dashboard: read-only views of GPU NodePools, NodeClaim acquisition, shortfalls, idle GPU-hours and per-model GPU activity. The api-server serves them from the GPU database, which the chart deploys only with `gpu.enabled` (platform bean plat-pwa3r5bk).
The dashboard's nginx allows only listed API routes, and the dashboard reads its feature flags from the `/config.json` the chart renders.

## Decision

- `featureFlags.enableGpuPoolsPreview`, default false, turns the views on.
- The chart sets `"enableGpuPoolsPreview": true` in `/config.json` and allows `GET /v1/gpu/status`, `/v1/gpu/pools`, `/v1/gpu/pools/<nodePool>` and `/v1/gpu/models/<namespace>/<model>` only when both the flag and `gpu.enabled` are true. Only GET is allowed; the views have no write route.
- `gpu.enabled` is read through `default dict`, so `helm upgrade --reuse-values` on values that predate the `gpu` block renders the flag as false.

## Options considered

- Turning the views on with `gpu.enabled` alone: rejected. The views are a preview and stay off until asked for.
- Allowing the routes with the flag alone: rejected. Without the GPU database the api-server answers 501 on every route, so the dashboard would show an entry that can't work.

## Provenance

Stated: THO-900; platform bean plat-pwa3r5bk.
