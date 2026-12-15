---
# helm-ih802iwe
title: GPU collection runs in a separate read-only worker behind gpu.enabled
status: accepted
type: design
tags:
    - chart
    - gpu
    - rbac
    - worker
decided_at: 2026-12-15
refs:
    - linear:THO-384
    - code:charts/thoras/templates/gpu-worker/deployment.yaml
    - code:charts/thoras/templates/gpu-worker/rbac.yaml
    - code:charts/thoras/tests/gpu_worker_test.yaml
created_at: 2026-12-15T17:20:53Z
updated_at: 2026-12-15T17:20:53Z
---

## Context
GPU collection records raw GPU node, pod, Karpenter and event data from the Kubernetes API, plus DCGM exporter and Triton series from Prometheus, into the Thoras database for later analysis (THO-384). It must run on clusters in recommendation mode, where Thoras changes nothing, so it must never write to the Kubernetes API, and existing installs must not change unless they opt in.

## Decision
- **A flag in the existing `thoras` chart**, `gpu.enabled`, default `false`. Rejected: a separate chart, which would need its own database wiring, release pipeline and install docs for one feature that shares the worker image and database.
- **A separate `thoras-gpu-worker` Deployment** of the worker image, run with `SERVICE_ENABLE_GPU_COLLECTOR` and `SERVICE_GPU_COLLECTOR_ONLY` set (`--enable-gpu-collector --gpu-collector-only`), so it runs only GPU collection. The main worker never gets these variables. Rejected: turning collection on in the main worker, which shares its CPU, memory, database pool and failure domain with forecasting and cost jobs; a large GPU cluster's informers and Prometheus queries would compete with them. Settings are passed as `SERVICE_*` variables, the worker's convention for every flag. It uses the main worker's DSN, pool settings, image tag, metrics port and security context, and migrates on start like every database component.
- **Read-only RBAC of its own.** A dedicated ServiceAccount bound to a ClusterRole with only `get`, `list` and `watch` on core `nodes`, `pods`, `events`, `events.k8s.io` `events`, and `karpenter.sh` `nodeclaims`, `nodepools`. It is cluster-wide even with `rbac.namespaces`, since Nodes, NodeClaims and NodePools are cluster-scoped and GPU pods can run in any namespace (the same reasoning as the worker's cluster-wide Event read in helm-aa4o0jqe). Rejected: reusing `thoras-worker`, whose ServiceAccount can evict pods, resize pods and write `thoras.ai` objects. Tests pin the exact rules, so adding any verb fails them.
- **Flag-off parity.** With `gpu.enabled` false, or the `gpu` block absent from stored values (`--reuse-values`), every GPU template renders nothing and the chart's output is byte-identical to the previous release. Every read goes through `default dict` or `dig`, so `--reuse-values --set gpu.enabled=true` renders with chart defaults.
- **NetworkPolicy by port.** With `networkPolicy.enabled`, the GPU worker gets a policy like the other components, allowing egress to `gpu.prometheus.url`'s port at any address, since a policy can't match a hostname. `gpu.worker.extraEgressRules` and `gpu.worker.extraIngressRules` add rules, as the other components' extra rules do (for example, a Prometheus in another namespace scraping the metrics port). The render fails on a URL that is not `http(s)` with a host.
- One replica, with no PodDisruptionBudget: each replica runs every GPU collector, so the values and README say to keep `gpu.worker.replicas` at 1 unless the worker image coordinates replicas, and a collector that tolerates gaps needs no disruption budget.

## Consequences
The GPU worker needs a worker image whose platform release has the GPU collector flags; an older image ignores the `SERVICE_GPU_*` variables and runs as a second full worker with read-only RBAC, picking up the main worker's jobs and failing their writes. The chart can't detect the image's capabilities, so the values and README say not to enable `gpu.enabled` before that release.
