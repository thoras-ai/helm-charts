---
# helm-kvvwnf5s
title: Worker and operator read pods in an unlisted release namespace
status: accepted
type: decision
tags:
    - chart
    - rbac
    - namespaced-mode
    - telemetry
decided_at: 2026-12-17
refs:
    - linear:THO-333
    - pr:thoras-ai/platform#5860
    - bean:helm-aa4o0jqe
    - bean:helm-q7m2xk4d
    - bean:helm-d98t3hol
    - code:charts/thoras/templates/worker/rbac.yaml
    - code:charts/thoras/templates/operator/rbac.yaml
created_at: 2026-12-17T20:17:39Z
updated_at: 2026-12-17T20:17:39Z
---

## Context
The worker and operator send a startup record that reads the component's own pod in the release namespace (THO-333).
The worker's heartbeat lists pods, Deployments, StatefulSets and pod metrics in the release namespace.
With `rbac.namespaces` set, workload reads are granted only in the listed namespaces (helm-aa4o0jqe). An install that does not list the release namespace gets a forbidden error on these reads.

## Decision
- When `rbac.namespaces` is set and does not list the release namespace, the chart renders a `thoras-worker-release-namespace` and a `thoras-operator-release-namespace` Role and RoleBinding in the release namespace.
- The worker Role grants `get` and `list` on `pods`, `list` on `apps/deployments` and `apps/statefulsets`, and `list` on `metrics.k8s.io/pods`.
- The operator Role grants `get` on `pods`. The startup record reads only the operator's own pod.
- In cluster-wide mode, and when the release namespace is listed, neither Role renders.
- In those modes the workload ClusterRoles and Roles already grant these reads. A chart test asserts that the cluster-wide ClusterRoles keep them, so narrowing `thoras.workloadReadRules` fails a test.

## Options considered
- Render the Roles in both RBAC modes, as the api-server's release-namespace Role does (helm-q7m2xk4d). Rejected: the grants would duplicate existing ones and add objects to every cluster-wide install. The risk helm-d98t3hol names, a later narrowing of the broad role going unnoticed, is covered by the cluster-wide test instead.
- Add the release namespace to `rbac.namespaces` implicitly. Rejected: it would also grant the wider workload write rules there.
- Require namespaced installs to list the release namespace. Rejected: existing installs would keep sending forbidden warnings until someone changes their values.

## Consequences
- The worker and operator behave differently from the api-server, whose release-namespace Role always renders.
- The reads cover every pod in the release namespace, not only the Thoras ones.

## Provenance
Stated: THO-333, platform#5860 and the current templates.
Inferred: none.
