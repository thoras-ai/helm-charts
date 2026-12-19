---
# helm-i9f4flav
title: featureFlags.enableCpuStartupBoost also grants and fences the operator's pod patch from 5.23.0
status: accepted
type: decision
tags:
    - startup-boost
    - feature-flag
decided_at: 2026-12-18
refs:
    - linear:THO-625
    - commit:f05c44b
    - commit:f43e8296d
    - pr:thoras-ai/helm-charts#1054
    - code:charts/thoras/templates/operator/startup-boost-admission-policy.yaml
    - code:charts/thoras/UPGRADE.md
    - bean:helm-4627d9vk
supersedes:
    - helm-d5wj6s9w
created_at: 2026-12-19T03:08:54Z
updated_at: 2026-12-19T03:08:54Z
---

## Context

helm-d5wj6s9w made `featureFlags.enableCpuStartupBoost` the chart's only switch for CPU startup boost, when the platform only added the `startup_boost` field and nothing acted on it. The platform now acts on it: the operator's webhook boosts pods and the operator ends each boost with an in-place resize. Removing the `thoras.ai/startup-boost` marker when a boost ends needs `patch` on pods (helm-4627d9vk). Chart 5.23.0 takes platform 4.142.0.

## Decision

- `featureFlags.enableCpuStartupBoost`, default false, stays the only chart switch for the boost.
- With the flag on, the chart sets `SERVICE_CPU_STARTUP_BOOST_ENABLED: "true"` on the operator and worker, as before. Off, the variable is absent. The API server never gets it.
- From 5.23.0 the flag also grants the operator role `patch` on pods and renders the two copies of the `thoras-operator-startup-boost-marker` ValidatingAdmissionPolicy and binding that fence it (helm-4627d9vk).
- With the flag on, the render fails with a message naming Kubernetes 1.30 on a cluster without ValidatingAdmissionPolicy. Turning the flag off is the way through; the boost itself needs Kubernetes 1.33.

## Options considered

- A second flag for the pod patch: rejected. The grant exists only to remove the boost's marker, so a separate switch would add a state with the boost on and markers never removed, with no use.

## Consequences

- Turning the flag on rolls the operator and worker, and grants and fences the pod patch.
- Upgrading to 5.23.0 with the flag on fails before any change on a cluster older than Kubernetes 1.30 (`charts/thoras/UPGRADE.md`).
- Turning the flag off or uninstalling leaves the hook copy of the policy and binding, removed with `kubectl delete`.
- With the flag off, the chart renders no env var, no pod patch grant and neither policy copy.

## Provenance

Stated: helm-d5wj6s9w, helm-4627d9vk, THO-625, the 5.23.0 release (f05c44b) and #1054 (f43e8296d).
