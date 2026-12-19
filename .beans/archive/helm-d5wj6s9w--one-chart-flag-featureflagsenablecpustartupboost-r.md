---
# helm-d5wj6s9w
title: One chart flag, featureFlags.enableCpuStartupBoost, rendered only when true
status: superseded
type: decision
priority: normal
tags:
    - startup-boost
    - feature-flag
decided_at: 2026-12-16
refs:
    - linear:THO-622
    - code:charts/thoras/values.yaml
created_at: 2026-12-17T04:51:02Z
updated_at: 2026-12-19T03:09:03Z
---

## Context

CPU startup boost (THO-621) raises a container's CPU request while a pod starts and returns it to the recommendation afterwards. The platform gates it behind `SERVICE_CPU_STARTUP_BOOST_ENABLED` on the operator and worker. The first platform change adds only the `startup_boost` field on AIScaleTargets, templates and grouping rules; nothing acts on it yet.

## Decision

- `featureFlags.enableCpuStartupBoost`, default false, is the only chart switch for this work.
- The chart sets `SERVICE_CPU_STARTUP_BOOST_ENABLED: "true"` on the operator and worker only when the flag is true. Off, the variable is absent and the binaries default to false. The API server never gets it.
- This follows the pattern of `featureFlags.enableGrouping` (helm-didfzfel).

## Options considered

- Always rendering the variable as "true"/"false", as `enableModelGroups` does: changes the operator and worker pod templates on upgrade for every install that never uses the feature.
- Shipping the flag later, with the platform change that acts on it: rejected so the chart value exists before the feature does, and the platform and chart flags land under the same issue.

## Consequences

- With the flag off, the default render is unchanged apart from the CRDs.
- Turning the flag on rolls the operator and worker.
- Older platform images ignore the variable, so the chart can ship before the platform release.

## Provenance

Stated: THO-621, THO-622. Inferred: the default render diff (snapshot tests unchanged).
