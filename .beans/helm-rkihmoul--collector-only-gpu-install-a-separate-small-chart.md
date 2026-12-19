---
# helm-rkihmoul
title: Collector-only GPU install as a separate chart, with the export served by the GPU worker
status: accepted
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
    - linear:THO-892
    - pr:thoras-ai/helm-charts#1044
    - pr:thoras-ai/platform#5825
    - code:charts/thoras/charts/thoras-gpu/templates/_worker.tpl
    - code:charts/thoras/charts/thoras-gpu/templates/_database.tpl
    - code:charts/thoras-gpu-collector/templates/_helpers.tpl
    - code:charts/thoras-gpu-collector/templates/secret.yaml
created_at: 2026-12-18T21:04:36Z
updated_at: 2026-12-18T22:00:00Z
---

## Context
THO-891 asks for an install of only the GPU collector, its database and the diagnostics export, next to an existing `thoras` release that must not change, with no operator, no webhooks, no CRDs and no cluster-scoped writes. Today the collector exists only behind `gpu.enabled` in the `thoras` chart (helm-ih802iwe).

## What serves the GPU export today
Only the api-server, and it can't be reused in a collector-only install. It needs the main Thoras database and the `thoras.ai` CRDs, ships every route of the product API including the mutating ones, and adds a second set of cluster-wide watches. The existing release's api-server can't serve it either: the install must not change that release, and releases before platform 4.141.0 don't read the GPU database. Details are in THO-892.

## Export path
The GPU worker gets an opt-in export on its existing port at `/v1/export` (THO-892):

- Same query parameters (`start`, `end`, `include-metrics`) and the same layout for the `gpu/` part of the bundle as the api-server's export.
- Reads only the GPU database, on a small pool of its own, so an export never takes the collector's write connections. No new Kubernetes access.
- Enabled with `SERVICE_ENABLE_GPU_EXPORT=true` and guarded by `SERVICE_GPU_EXPORT_AUTH_SECRET`, sent as `Authorization: Bearer <secret>`, since `/metrics` on the same port is reachable from the namespace.
- The chart sets both as environment variables, not arguments, so a worker image without the export keeps collecting and answers `/v1/export` with 404, rather than crash-looping on an unknown flag.

Rejected:

- A slim api-server mode as a third Deployment. It isolates export load from collection, but adds a Deployment and an image entry point to review for a handler that only reads the GPU database.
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
- An export Service, `thoras-gpu-collector-export`, to the worker's metrics port, with `gpu.export.enabled` (default on).
- One ClusterRole and ClusterRoleBinding, get/list/watch only on core `nodes`, `pods`, `events` and `karpenter.sh` `nodeclaims`, `nodepools`, named `thoras-gpu-collector-<namespace>` so neither a `thoras` release nor another collector install clashes. Every other object is namespaced and prefixed `thoras-gpu-collector`, so it can share a namespace with `thoras` (the AGENTS.md rule), though its own namespace is the documented default. The pull Secret it creates is `thoras-gpu-collector-registry`, never the `thoras` chart's `thoras-secret-registry`.
- No CRDs, webhooks, operator, api-server, dashboard, config-controller or `thoras-monitor-config`. The GPU-only worker process reads none of that config and starts without the mount.
- No FIPS mode: `fips.enabled` fails the render, as `gpu.enabled` with `fips.enabled` does in `thoras`, since the GPU database's TimescaleDB image has no FIPS build. The chart has no `fips` value, so without the check a values file carried over from `thoras` would silently install non-FIPS images.
- Credentials: the GPU database password, its DSN and the export secret come from `existingSecret`, or from a chart-created `thoras-gpu-collector` Secret that keeps its values across upgrades with `lookup` and survives uninstall with `helm.sh/resource-policy: keep`, so a reinstall opens the kept database. helm-ih802iwe rejected `lookup` because Argo CD and `helm template` re-roll the value; here the database also sets its password on every start (the `postStart` hook already in the template), and the values and README tell Argo CD users to set `existingSecret`. Rejected: bundling config-controller, a second credential controller with namespace-wide Secret and Deployment writes, for two values.
- Reuse: the GPU templates and their two GPU-only helpers move into a library chart, `thoras-gpu`, kept unpacked at `charts/thoras/charts/thoras-gpu/`; `charts/thoras-gpu-collector/charts/thoras-gpu` is a symlink to it. Each object is a named template taking the chart root and a config dict that names the objects and turns parts on (monitor ConfigMap mounts for `thoras`, the export for the collector). The templates call the generic helpers (labels, annotations, env, image tag, secret refs, TLS, telemetry) through the calling chart's prefix, so `thoras` keeps its helpers where they are and the collector defines its own. Values are read at the `thoras` chart's paths, so a `gpu` block carries over between the charts.
  - Unpacked, not `file://` with `helm dependency build`: environments install `thoras` from a git checkout of `charts/thoras` (the helm-git plugin's sparse checkout), which would not contain a sibling directory, and CI and `release.yml` need no new step.
  - The `thoras` chart's render is byte-identical before and after the move, checked by rendering it at both commits under its default values, `gpu.enabled`, the sizing values recommended in THO-384, GPU variants with NetworkPolicies, TLS and telemetry, and every `set` and `values` block in its unit tests. Failed renders keep the same template and message; only their line numbers move.
  - Rejected: copying the templates into the new chart, which drift; and a profile, above.
- `release.yml` doesn't list the new chart, so merging the chart at `0.1.0` publishes nothing. Its first release PR adds the version check and the package line, once a platform release has the export.

## Consequences
The collector-only install's export needs a platform release with `--enable-gpu-export` (THO-892); with 4.141.0 it collects and the export answers 404. A change to a `thoras-gpu` template changes both charts. With the export on the collector, a large export competes with collection for CPU in one pod; the separate pool keeps it off the collector's connections.
