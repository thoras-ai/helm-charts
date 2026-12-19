# Thoras GPU Collector

This chart installs only Thoras GPU data collection: a GPU worker that records
GPU nodes, pods, Karpenter NodeClaims and NodePools, Events, and DCGM exporter
and Triton series from Prometheus into a TimescaleDB of its own, and serves
that data as a diagnostics export. It is the same collector the
[thoras](../thoras/README.md) chart runs with `gpu.enabled`, packaged for
clusters where the thoras release can't change.

![Version: 0.1.0](https://img.shields.io/badge/Version-0.1.0-informational?style=flat-square)

## What it installs

| Object | Name |
| --- | --- |
| GPU worker Deployment, ServiceAccount, metrics Service | `thoras-gpu-collector-worker` |
| Export Service | `thoras-gpu-collector-export` |
| GPU database Deployment, ServiceAccount, Service | `thoras-gpu-collector-database` |
| GPU database PVC, kept on uninstall | `thoras-gpu-collector-database-data` |
| Credentials Secret, kept on uninstall, unless `existingSecret` | `thoras-gpu-collector` |
| ClusterRole and ClusterRoleBinding | `thoras-gpu-collector-<namespace>` |
| With `networkPolicy.enabled`, NetworkPolicies | `thoras-gpu-collector-worker`, `thoras-gpu-collector-database` |
| With `serviceMonitor.enabled`, a ServiceMonitor | `thoras-gpu-collector-worker` |
| With `imageCredentials.password`, a pull Secret | `thoras-gpu-collector-registry` |

The ClusterRole grants only `get`, `list` and `watch` on core `nodes`, `pods`
and `events`, and on `karpenter.sh` `nodeclaims` and `nodepools`. The chart
has no operator, admission webhooks, CRDs, api-server or dashboard, and the
GPU worker never writes to the Kubernetes API.

Every name differs from the thoras chart's, so it installs next to a thoras
release, in its own namespace or in the thoras release's, without changing
that release. One install per namespace.

## Install

```sh
helm install thoras-gpu-collector thoras/thoras-gpu-collector \
  -n thoras-gpu-collector --create-namespace \
  --set imageCredentials.password="$LICENSE_KEY" \
  --set gpu.prometheus.url=http://prometheus-server.monitoring.svc:9090
```

In a thoras release's namespace, reuse its pull Secret with
`--set imageCredentials.secretRef=thoras-secret-registry` instead of the
license key.

Size the GPU database for the cluster as for the thoras chart's `gpu` block:
`gpu.maxStorageMB`, `gpu.database.resources` and `gpu.worker.resources` take
the same values, and the GPU database derives its memory settings from its
limit only when the volume is first created.

## Export

The GPU worker serves `GET /v1/export` with the api-server's query parameters
(`start`, `end`, `include-metrics`) and the `gpu/` part of its diagnostics
bundle. It needs a platform release whose worker has the GPU export; an older
image keeps collecting and answers 404.

```sh
kubectl -n thoras-gpu-collector port-forward svc/thoras-gpu-collector-export 8080 &
SECRET=$(kubectl -n thoras-gpu-collector get secret thoras-gpu-collector \
  -o jsonpath='{.data.gpu-export-auth-secret}' | base64 -d)
curl -fsS -H "Authorization: Bearer $SECRET" \
  "http://localhost:8080/v1/export?include-metrics=true&start=2026-12-01T00:00:00Z&end=2026-12-02T00:00:00Z" \
  -o gpu-export.zip
```

Export a day or so at a time: a bundle over the whole retention window of a
large cluster can be many GB.

## Uninstall

```sh
helm uninstall thoras-gpu-collector -n thoras-gpu-collector
```

The PVC and the credentials Secret stay, so a reinstall under the same release
name and namespace reuses the data. To remove them:

```sh
kubectl -n thoras-gpu-collector delete pvc thoras-gpu-collector-database-data
kubectl -n thoras-gpu-collector delete secret thoras-gpu-collector
```

## Values

| Key | Default | Description |
| --- | --- | --- |
| `thorasVersion` | `"4.143.0"` | Platform release of the worker image |
| `cluster.name` | `""` | Cluster name passed to the GPU worker |
| `imageCredentials.registry` | `"us-east4-docker.pkg.dev/thoras-registry/platform"` | Image registry |
| `imageCredentials.username` | `"_json_key_base64"` | Registry user |
| `imageCredentials.password` | `""` | Registry license key, stored in `thoras-gpu-collector-registry`. Set this or `secretRef` |
| `imageCredentials.secretRef` | `""` | Existing pull Secret in the namespace |
| `imageCredentials.imagePullSecretInDeployment` | `false` | Also list `secretRef` on the pods |
| `imagePullPolicy` | `"IfNotPresent"` | Image pull policy |
| `logLevel` | `info` | Log level |
| `existingSecret` | `""` | Existing Secret with `gpu-timescale-password`, `gpu-timescale-dsn` and `gpu-export-auth-secret`; empty creates and keeps `thoras-gpu-collector`. Set it under Argo CD or `helm template` |
| `gpu.prometheus.url` | `""` | Prometheus with DCGM exporter and Triton series; empty collects Kubernetes data only |
| `gpu.collectionInterval` | `5m` | How often each collector runs |
| `gpu.retention` | `1440h` | How long GPU rows are kept |
| `gpu.maxStorageMB` | `2048` | Size of the GPU tables above which writes pause; sizes the PVC |
| `gpu.database.persistence.size` | `""` | PVC size; empty derives `gpu.maxStorageMB` plus 50% |
| `gpu.database.persistence.storageClassName` | `""` | PVC StorageClass; empty falls back to `metricsCollector.persistence.storageClassName`, then the default |
| `gpu.database.resources` | 100m and 256Mi requests, 512Mi limit | GPU database resources |
| `gpu.worker.postgresqlMaxConns` | `4` | GPU worker's connection pool |
| `gpu.worker.replicas` | `1` | Keep at 1 |
| `gpu.worker.resources` | 100m and 512Mi requests, 2Gi limit | GPU worker resources |
| `gpu.worker.nodeSelector` | `{}` | Merged over `nodeSelector` |
| `gpu.worker.tolerations` | `[]` | Added to `tolerations` |
| `gpu.worker.extraEgressRules` | `[]` | Extra NetworkPolicy egress rules for the GPU worker |
| `gpu.worker.extraIngressRules` | `[]` | Extra NetworkPolicy ingress rules for the GPU worker |
| `gpu.export.enabled` | `true` | Serve the GPU export from the worker, with its Service |
| `gpu.export.authSecret` | `true` | Require `Authorization: Bearer` with `gpu-export-auth-secret` |
| `gpu.export.service.port` | `8080` | Export Service port |
| `metricsCollector.timescale.image` | `"timescaledb"` | GPU database image |
| `metricsCollector.timescale.imageTag` | `"2.28.5-pg16"` | GPU database image tag |
| `metricsCollector.timescale.extensionVersion` | `"2.28.5"` | TimescaleDB extension version; keep it matching the tag |
| `metricsCollector.timescale.containerPort` | `5432` | GPU database port |
| `metricsCollector.persistence.storageClassName` | `""` | Fallback StorageClass for the PVC |
| `metricsCollector.disruptionProtection.clusterAutoscaler` | `false` | Mark the GPU database pod not safe to evict |
| `metricsCollector.disruptionProtection.karpenter` | `false` | Mark the GPU database pod do-not-disrupt |
| `thorasWorker.imageTag` | `""` | Worker image tag; empty uses `thorasVersion` |
| `thorasWorker.logLevel` | `""` | GPU worker log level; empty uses `logLevel` |
| `thorasWorker.queriesPerSecond` | `""` | Kubernetes client QPS; empty uses `queriesPerSecond` |
| `thorasWorker.postgresql.maxConnIdleTime` | `""` | Overrides `postgresql.maxConnIdleTime` |
| `thorasWorker.postgresql.maxConnLifetime` | `""` | Overrides `postgresql.maxConnLifetime` |
| `thorasWorker.prometheus.enabled` | `true` | Prometheus scrape annotations on the GPU worker |
| `thorasWorker.prometheus.port` | `9102` | Port for metrics, probes and the export |
| `postgresql.maxConnIdleTime` | `5m` | Connection idle time |
| `postgresql.maxConnLifetime` | `1h` | Connection lifetime |
| `queriesPerSecond` | `"50"` | Kubernetes client QPS |
| `networkPolicy.enabled` | `false` | NetworkPolicies for both pods |
| `networkPolicy.flavor` | `kubernetes` | `kubernetes` or `cilium` |
| `networkPolicy.apiServerPorts` | `[443, 6443]` | Ports the Kubernetes API server listens on |
| `serviceMonitor.enabled` | `false` | ServiceMonitor for the GPU worker |
| `serviceMonitor.interval` | `""` | Scrape interval |
| `serviceMonitor.additionalLabels` | `{}` | ServiceMonitor labels |
| `env` | `[]` | Extra environment variables for both containers |
| `proxy.httpProxy` | `""` | HTTP proxy |
| `proxy.httpsProxy` | `""` | HTTPS proxy |
| `proxy.noProxy` | `""` | Proxy exclusions |
| `nodeSelector` | `{}` | Node selector for both pods |
| `tolerations` | `[]` | Tolerations for both pods |
| `affinity` | `{}` | Affinity for both pods |
| `priorityClassName` | `""` | PriorityClass for both pods |
| `topologySpreadConstraints` | `[]` | Topology spread constraints for both pods |
| `podAnnotations` | `{}` | Annotations on both pods |
| `labels` | `{}` | Labels on every object and pod |
