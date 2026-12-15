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
    - code:charts/thoras/templates/gpu-worker/network-policy.yaml
    - pr:thoras-ai/helm-charts#1044
    - pr:thoras-ai/platform#5825
    - code:charts/thoras/tests/gpu_worker_test.yaml
created_at: 2026-12-15T17:20:53Z
updated_at: 2026-12-15T22:00:00Z
---

## Context
GPU collection records raw GPU node, pod, Karpenter and event data from the Kubernetes API, plus DCGM exporter and Triton series from Prometheus, into the Thoras database for later analysis (THO-384). It must run on clusters in recommendation mode, where Thoras changes nothing, so it must never write to the Kubernetes API, and existing installs must not change unless they opt in.

## Decision
- **A flag in the existing `thoras` chart**, `gpu.enabled`, default `false`. Rejected: a separate chart, which would need its own database wiring, release pipeline and install docs for one feature that shares the worker image and database.
- **A separate `thoras-gpu-worker` Deployment** of the worker image, run with `SERVICE_ENABLE_GPU_COLLECTOR` and `SERVICE_GPU_COLLECTOR_ONLY` set (`--enable-gpu-collector --gpu-collector-only`), so it runs only GPU collection. The main worker never gets these variables. Rejected: turning collection on in the main worker, which shares its CPU, memory, database pool and failure domain with forecasting and cost jobs; a large GPU cluster's informers and Prometheus queries would compete with them. Settings are passed as `SERVICE_*` variables, the worker's convention for every flag. It uses the main worker's DSN, connection idle time and lifetime, image tag, metrics port and security context, and migrates on start like every database component.
- **Read-only RBAC of its own.** A dedicated ServiceAccount bound to a ClusterRole with only `get`, `list` and `watch` on core `nodes`, `pods`, `events`, and `karpenter.sh` `nodeclaims`, `nodepools`. It grants no `events.k8s.io` access, since the collector reads only core v1 Events. It is cluster-wide even with `rbac.namespaces`, since Nodes, NodeClaims and NodePools are cluster-scoped and GPU pods can run in any namespace (the same reasoning as the worker's cluster-wide Event read in helm-aa4o0jqe). Rejected: reusing `thoras-worker`, whose ServiceAccount can evict pods, resize pods and write `thoras.ai` objects. Tests pin the exact rules, so adding any verb fails them.
- **Flag-off parity.** With `gpu.enabled` false, or the `gpu` block absent from stored values (`--reuse-values`), every GPU template renders nothing and the chart's output is byte-identical to the previous release. Every read goes through `default dict` or `dig`, so `--reuse-values --set gpu.enabled=true` renders with chart defaults.
- **NetworkPolicy by port.** With `networkPolicy.enabled`, the GPU worker gets a policy like the other components, allowing egress to `gpu.prometheus.url`'s port at any address, since a policy can't match a hostname. `gpu.worker.extraEgressRules` and `gpu.worker.extraIngressRules` add rules, as the other components' extra rules do (for example, a Prometheus in another namespace scraping the metrics port). The render fails on a URL that is not `http(s)` with a host.
- **An argument as well as an env var, as a rollout guard.** The container also gets `args: ["--gpu-collector-only"]`. The image has no `ENTRYPOINT`, so the chart's `command: ["/app/worker"]` plus these args is the whole argv. A worker image without the flag rejects it: tested against a worker image built before the GPU collector (see thoras-ai/platform#5825), it prints `Error: unknown flag: --gpu-collector-only` and exits before any start hook runs. It exits with status `0`, not non-zero, because `humacli` (v2.39.1) ignores the error from cobra's `Execute()`. Under the Deployment's `restartPolicy: Always` the container is restarted either way, so the pod crash-loops and never runs as a second full worker; the guard holds, though its exit status doesn't flag the cause. A worker that knows the flag reads `SERVICE_GPU_COLLECTOR_ONLY` as the flag's default, so the two agree. Rejected: env only, where an older image ignores the unknown variables and starts a full worker.
- **Its own database pool, `gpu.worker.postgresqlMaxConns`, default 4**, as `SERVICE_POSTGRESQL_MAX_CONNS`, instead of the main worker's `thorasWorker.postgresql.maxConns` or `postgresql.maxConns`. Rejected: inheriting the main worker's pool (20 by default), which would let GPU collection hold up to that many more connections on a shared database. Raising the main worker's pool leaves the GPU worker's unchanged.
- **Defaults sized for a large GPU cluster left unattended.** `gpu.collectionInterval` is `5m`: about 7 DCGM fields x 288 rows per GPU per day plus 288 per Triton series, so 1,000 GPUs store about 2 million DCGM rows a day; `60s` was rejected as five times that for raw data analyzed offline. `gpu.maxStorageMB` (default 2048, `SERVICE_GPU_MAX_STORAGE_MB`) caps the GPU tables: above it the worker pauses GPU writes and resumes once retention or compression brings them under, so GPU data can't fill a shared database. The bundled TimescaleDB's default 3Gi PVC (or `emptyDir`) is too small for that cap next to the existing metrics; the values and README say to set `metricsCollector.persistence.pvcStorageRequestSize` before install or lower the cap, rather than the chart raising the PVC default, which would change installs that never enable GPU.
- **Database egress follows the main worker's.** The chart opens no egress to an external database for any component; with `externalTimescale` the main worker reaches it through `thorasWorker.extraEgressRules`. With `externalTimescale` set, the GPU worker's policy appends those rules after `gpu.worker.extraEgressRules`, so it reaches the database with no extra values. Rejected: a separate GPU database-egress value, which an install would have to keep in step with the worker's; and appending them with the bundled database, where in-namespace egress already covers it and the main worker's other rules (Cost Explorer, CUR) aren't needed. The cost is that the GPU worker can also reach anything else in those rules.
- **Memory sized for the startup list, request `512Mi`, limit `2Gi`.** The GPU worker's pod informer covers every pod in the cluster, and the first list is decoded whole before each object is trimmed, so memory peaks at startup and on each relist rather than at steady state. On a cluster of about 30,000 pods that peak is unmeasured, so the limit is set well above the earlier `1Gi` to keep the worker from being OOMKilled on start while it runs unattended; the request stays modest so scheduling cost is close to the old default. The template's fallback, used when stored values predate `gpu.worker.resources`, matches. Rejected: keeping `1Gi` and relying on installs to raise it, since an OOMKill at startup crash-loops the only replica and stops all GPU collection.
- **Probes on `/health`.** Startup, readiness and liveness all use the worker's `/health` on the metrics port. Which conditions each reports (collection loop alive for liveness, database write failures for readiness) is defined by the worker in thoras-ai/platform#5825; the chart follows its final paths and adds none of its own.
- One replica, with no PodDisruptionBudget: each replica runs every GPU collector, so the values and README say to keep `gpu.worker.replicas` at 1 unless the worker image coordinates replicas, and a collector that tolerates gaps needs no disruption budget.

## Consequences
The GPU worker needs a worker image whose platform release has the GPU collector flags. With an older image the pod crash-loops on the unknown `--gpu-collector-only` argument rather than running as a second full worker; its restarts exit with status 0, so check the image version when the GPU worker restarts without an error status. A large GPU cluster on the bundled database needs its PVC sized at install.
