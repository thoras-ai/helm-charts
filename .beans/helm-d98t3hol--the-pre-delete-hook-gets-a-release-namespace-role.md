---
# helm-d98t3hol
title: The pre-delete hook gets a release-namespace Role to stop the operator
status: accepted
type: decision
tags:
    - chart
    - rbac
    - uninstall
decided_at: 2026-12-09
refs:
    - linear:THO-441
    - code:charts/thoras/templates/operator/pre-delete-hook-rbac.yaml
    - bean:helm-aa4o0jqe
created_at: 2026-12-10T07:43:26Z
updated_at: 2026-12-10T07:43:26Z
---

## Context
The operator's pre-delete hook scales the operator to zero and waits for its pods to exit before its final AIScaleTarget check (THO-441, platform bean plat-4id0vn7r). With `rbac.namespaces`, the operator's Roles may leave out the release namespace, so the hook could not scale the operator there.

## Decision
- Role and RoleBinding `thoras-pre-delete-hook` in the release namespace, bound to the operator's service account, render in both RBAC modes.
- They grant `get` on Deployment `thoras-operator`, `patch` on its `deployments/scale`, and `list` on pods. The Deployment grants are limited by name.
- This adds to the release-namespace exceptions listed in helm-aa4o0jqe.

## Options considered
- Render the Role only with `rbac.namespaces`: rejected. The hook would depend on the operator's broad ClusterRole in the default mode, and a later narrowing of that role would break it without a test failing.

## Consequences
- The operator's service account can list pods in the release namespace in namespaced mode.
- Operator images without the THO-441 change ignore the Role.

## Provenance
Stated: THO-441, `charts/thoras/templates/operator/pre-delete-hook-rbac.yaml`.
Inferred: nothing material.
