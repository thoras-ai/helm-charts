---
# helm-rkihmoul
title: Collector-only GPU install as a separate chart, with the export served by the GPU worker
status: draft
type: design
tags:
    - chart
    - gpu
    - rbac
    - packaging
decided_at: 2026-12-18
refs:
    - linear:THO-891
    - linear:THO-384
    - linear:THO-602
    - pr:thoras-ai/helm-charts#1044
    - pr:thoras-ai/platform#5825
    - code:charts/thoras/templates/gpu-worker/rbac.yaml
created_at: 2026-12-18T21:04:36Z
updated_at: 2026-12-18T21:04:36Z
---

## Context
THO-891 asks for an install of only the GPU collector, its database and the diagnostics export, next to an existing `thoras` release that must not change, with no operator, no webhooks, no CRDs and no cluster-scoped writes. Today the collector exists only behind `gpu.enabled` in the `thoras` chart (helm-ih802iwe).

## What serves the GPU export today
Only the api-server. `GET /v1/export` is registered by the diagnostics handler in platform `go/internal/rest/diagnostics.go`; `loadGPU` writes `gpu/<table>.jsonl` through `GPURepository.ExportGPUTable` on the pool opened from `SERVICE_GPU_POSTGRESQL_DSN` (`go/cmd/api-server/main.go`). The GPU worker's server (`gpuRouter` in `go/cmd/worker/gpu_mode.go`) serves only `/health`, `/ready` and `/metrics`.

The api-server can't be reused in a collector-only install as it is:

- `NewApiConfig` always builds the main database pools, a River client, the Postgres blob store with its cleanup loop, and informers on AIScaleTargets, HPAs, VPAs, pods and the rest. With no main database, the only database to point it at is the GPU one, which would then take the api-server's blob, audit and River writes, and an api-server with `SERVICE_SHOULD_MIGRATE_ON_START` would migrate the main schema into it.
- `exportTargets` lists AIScaleTargets before streaming, so the export depends on the `thoras.ai` CRDs and their informer.
- It ships every route of the product API, including the mutating ones, and a second set of cluster-wide watches beside the existing release's and the GPU worker's. That is the surface the collector-only install exists to leave out, and it adds to the watch load noted in THO-602.

The existing release's api-server can't serve it either: the install must not change that release, and releases before platform 4.141.0 don't read `SERVICE_GPU_POSTGRESQL_DSN`.

## Export path (needs a platform change)
The GPU-only worker process gets an opt-in `--enable-gpu-export` (`SERVICE_ENABLE_GPU_EXPORT`, default false) that adds `GET /v1/export` to `gpuRouter`:

- Same query parameters as the api-server's (`start`, `end`, `include-metrics`), same bundle layout for the `gpu/` part plus `version.json` and `manifest.json`, so `go/devtools/import-diagnostics` loads it unchanged.
- Shared code, not a copy: move `loadGPU`, the zip and manifest writer and the GPU sample window out of `internal/rest` into a package both binaries use. The api-server's bundle doesn't change.
- Its own pool of at most 2 connections on the GPU database, as the api-server's, so an export never takes the collector's write connections. Rows stream from the database to the response, so memory doesn't grow with the range.
- Streaming only. No `/v1/exports` background builds, so no blob store and nothing staged in any database.
- Guarded by a shared secret in the `Authorization` header when set (the api-server's `--enable-simple-auth-secret` pattern), since `/metrics` on the same port is reachable from the namespace.
- No new Kubernetes access: the export reads only the GPU database.

Rejected:

- A slim api-server mode (`--gpu-diagnostics-only`) as a third Deployment. It isolates export load from collection, but adds a Deployment and an image entry point to review for a handler that only reads the GPU database, and the api-server's startup would need a second code path that skips most of `NewApiConfig`.
- The api-server as it is, pointed at the GPU database (above).
- `pg_dump` of the GPU database instead of the export. Still the better path for a full 60-day window (THO-384, gotcha 14), but it doesn't meet the acceptance criterion.

## Packaging as `charts/thoras-gpu-collector`
Rejected: a profile of the `thoras` chart (for example `gpuCollectorOnly: true`).

- A profile needs a guard in every one of the `thoras` chart's 100-odd templates, CRDs in `templates/crd/` included, and every future template has to remember it. A missed guard silently adds a write surface or a cluster-scoped clash to the install that exists to have neither. A separate chart can't grow one by accident, and a reviewer on the customer side can read all of it.
- Two releases of the `thoras` chart collide on CRDs, webhook configurations and ClusterRoles (helm-cr00mg71). The profile would still carry the fixed `thoras-gpu-worker` ClusterRole name, which clashes with a `thoras` release that has `gpu.enabled` on.
- Its own version: collector fixes ship without a `thoras` release, and a `thoras` release never changes the collector-only install.

This narrows helm-ih802iwe's rejection of a separate chart, which was about delivering GPU collection to customers who can upgrade `thoras`; that path stays as it is.

What the chart renders:

- The GPU worker and GPU database from helm-ih802iwe (Deployments, Services, ServiceAccounts, the kept PVC, NetworkPolicies, optional ServiceMonitor), with the same probes, `Recreate`, storage cap, PVC sizing and keep policy.
- One ClusterRole and ClusterRoleBinding, get/list/watch only on core `nodes`, `pods`, `events` and `karpenter.sh` `nodeclaims`, `nodepools`, named `thoras-gpu-collector-<namespace>` so neither a `thoras` release nor another collector install clashes. Every other object is namespaced and prefixed `thoras-gpu-collector`, so it can share a namespace with `thoras` (the AGENTS.md rule), though its own namespace is the documented default.
- No CRDs, webhooks, operator, api-server, dashboard, config-controller or `thoras-monitor-config`. The GPU-only worker process reads none of that config; check its startup without the mount.
- Credentials: the GPU database password and the export secret come from an existing Secret the installer names, or a chart-created Secret that keeps its value across upgrades with `lookup` and `helm.sh/resource-policy: keep`. helm-ih802iwe rejected `lookup` because Argo CD and `helm template` re-roll the value; here the database sets its password on every start (the `postStart` hook already in the template), and the docs tell Argo CD users to name an existing Secret. Rejected: bundling config-controller, a second credential controller with namespace-wide Secret and Deployment writes, for two values.
- Reuse: the GPU templates move into a library chart, `charts/thoras-gpu-lib`, that both charts depend on with `file://`. The `thoras` chart's render must stay byte-identical (snapshot tests), and `release.yml` runs `helm dependency build` before packaging and lists the new chart. Rejected: copying the templates, which drift.

## Verification plan for the build
- `helm template` of the new chart, checked by the RBAC script: only get/list/watch cluster-wide, no admission webhooks, no CRDs.
- On a throwaway minikube profile: install `thoras` 5.22.0 normally, install the collector-only chart beside it, diff `helm get manifest` of the `thoras` release before and after, pull `/v1/export?include-metrics=true` through a port-forward (`gpu/` files present, sample tables empty without GPUs), uninstall the collector-only release, check the `thoras` release is intact.
- `helm unittest` and `helm lint` on all three charts.

## Consequences
The collector-only install needs a platform release with `--enable-gpu-export`; until then the chart can't meet the export criterion. With the export on the collector, a large export competes with collection for CPU in one pod; the separate pool keeps it off the collector's connections.
