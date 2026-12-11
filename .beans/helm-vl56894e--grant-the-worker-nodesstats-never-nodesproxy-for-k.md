---
# helm-vl56894e
title: Grant the worker nodes/stats, never nodes/proxy, for kubelet ephemeral-storage stats
status: accepted
type: decision
tags:
    - rbac
    - chart
    - network-policy
decided_at: 2026-12-10
refs:
    - linear:THO-474
    - code:charts/thoras/templates/worker/rbac.yaml
    - code:charts/thoras/templates/worker/network-policy.yaml
    - code:charts/thoras/values.yaml
created_at: 2026-12-11T02:10:58Z
updated_at: 2026-12-11T02:10:58Z
---

## Context

- The worker reads per-container ephemeral-storage usage from each node's kubelet `/stats/summary` (platform bean plat-cvs72hsx, THO-474).
- The kubelet authorizes that call as `get` on `nodes/stats`. The worker had no node subresource grants before.

## Decision

- `featureFlags.enableEphemeralStorageCollector` (default false) sets `SERVICE_ENABLE_EPHEMERAL_STORAGE_COLLECTOR` and renders ClusterRole and ClusterRoleBinding `thoras-worker-kubelet-stats` with `get` on `nodes/stats` only.
- The grant is a ClusterRole in both RBAC modes, because Nodes are cluster-scoped. It is an exception grant under helm-aa4o0jqe, like the autoscaler events ClusterRole.
- No Thoras ClusterRole grants `nodes/proxy`. It would expose the whole kubelet API, including exec into pods.
- With `networkPolicy.enabled`, the worker policy opens egress to TCP 10250: any destination in the kubernetes flavor, since node addresses aren't known to the chart, and `host` plus `remote-node` entities in the cilium flavor.
- `thorasWorker.kubeletInsecureTLS` (default false) sets `SERVICE_KUBELET_INSECURE_TLS`, for kubelets with self-signed serving certificates.
- Off by default, so an upgrade adds no grant, no egress and no kubelet calls. Off renders no `nodes/stats` grant and no kubelet egress; only the two worker env vars appear, set to false.
- Missing stored values render as off, matching helm-fvswe1cx.

## Options considered

- `nodes/proxy` through the API server proxy, which needs no egress rule. Rejected for privilege.
- A namespaced Role per `rbac.namespaces` entry. Not possible for a cluster-scoped resource.

## Consequences

- A kubelet on a port other than 10250 needs `thorasWorker.extraEgressRules` when network policies are on.
