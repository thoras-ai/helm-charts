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
- Both are pre-delete hooks with weight -1, created before the hook Job and deleted once it succeeds or fails. The operator's service account holds these grants only from the start of an uninstall's hooks until they finish. An interrupted `helm uninstall` can leave them until the next uninstall attempt. If helm times out while the hook Job is still running, helm deletes them and the Job falls back to sweeping ASTs with the operator running.
- This adds to the release-namespace exceptions listed in helm-aa4o0jqe.

## Options considered
- Render the Role only with `rbac.namespaces`: rejected. The hook would depend on the operator's broad ClusterRole in the default mode, and a later narrowing of that role would break it without a test failing.
- Install the Role and RoleBinding as ordinary chart resources: rejected. In namespaced mode the running operator would keep permission to scale itself to zero, and with it to take down the backends of its own admission webhooks, outside an uninstall.
- A separate service account for the hook: rejected. The hook also needs the operator's cluster-wide grants on templates and ASTs, which would have to be duplicated.

## Consequences
- During an uninstall, the operator's service account can list pods in the release namespace in namespaced mode.
- Operator images without the THO-441 change ignore the Role.

## Provenance
Stated: THO-441, `charts/thoras/templates/operator/pre-delete-hook-rbac.yaml`.
Inferred: nothing material.
