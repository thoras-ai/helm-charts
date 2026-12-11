---
# helm-didfzfel
title: One chart flag, featureFlags.enableGrouping, for CI workload sizing
status: accepted
type: decision
tags:
    - ci-grouping
    - feature-flag
decided_at: 2026-12-11
refs:
    - linear:THO-451
    - code:charts/thoras/values.yaml
created_at: 2026-12-11T07:19:35Z
updated_at: 2026-12-11T07:19:35Z
---

## Context

CI and run-to-completion workload sizing (THO-451 to THO-482) ships before it is ready for every customer. The platform gates it behind one flag, `SERVICE_ENABLE_GROUPING` (platform bean plat-lyavhicr). The grouping rules of M2 use the same flag.

## Decision

- `featureFlags.enableGrouping`, default false, is the only chart switch for this work.
- The chart sets `SERVICE_ENABLE_GROUPING: "true"` on the operator, worker and API server only when the flag is true. Off, the env var is absent and the binaries default to false.
- Later grouping values (caps, RBAC, webhook entry, alerts) key off the same value instead of adding another flag.

## Options considered

- Always rendering the env var as "true"/"false": changes every pod template on upgrade and restarts the operator, worker and API server for customers who never use the feature.

## Consequences

- With the flag off, the default render is unchanged from the previous chart apart from CRDs.
- Turning the flag on rolls the operator, worker and API server.

## Provenance

Stated: THO-451. Inferred: the render diff against `ci-grouping-m1` before this change.
