---
# helm-04xmmxe7
title: Protect the bundled TimescaleDB from Cluster Autoscaler by default and from Karpenter on opt-in
status: accepted
type: decision
tags:
    - chart
    - collector
    - timescaledb
    - availability
    - autoscaling
decided_at: 2026-12-10
refs:
    - linear:THO-414
    - pr:thoras-ai/helm-charts#407
    - pr:thoras-ai/helm-charts#976
    - code:charts/thoras/templates/collector/deployment.yaml
    - code:charts/thoras/values.yaml
    - doc:charts/thoras/README.md
created_at: 2026-12-10T16:27:11Z
updated_at: 2026-12-10T16:27:11Z
---

## Context
On 2026-12-08 Karpenter consolidated the dev node running `metrics-collector` and evicted the pod as Underutilized. Every database client failed for about 4 seconds, and a diagnostics export running at the time wrote 111 error files. On a default install the database is on an `emptyDir`, so the same eviction also deletes the stored metrics (helm-zl83osgp). The chart had no defence: the collector PDB is off by default, and `maxUnavailable: 1` on one replica allows the eviction anyway.

The chart set `karpenter.sh/do-not-disrupt` on this pod once and removed it after a customer's nodes stayed in drift through AMI and EKS upgrades (#407; helm-mt1qdfni). The console chart keeps the same annotation opt-in for that reason (#976).

## Decision
- `metricsCollector.disruptionProtection` has two settings, and both apply only when the database is bundled:
  - `clusterAutoscaler` defaults to `true` and sets `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"`. It only blocks Cluster Autoscaler scale-down. Cluster Autoscaler has no drift or expiry, and node group upgrades and `kubectl drain` don't read it, so it can't hold a node the way #407 did.
  - `karpenter` defaults to `false` and sets `karpenter.sh/do-not-disrupt: "true"`. The README states the cost: drift is held, spot interruptions stop the database uncleanly, and expiry waits for the NodePool's `terminationGracePeriod`.
- The chart's annotations go under the user's `podAnnotations`, global and component, so a user key always wins. The `thoras.podAnnotations` helper takes an optional `defaults` dict for this.
- A missing `disruptionProtection` block, as in stored values under `--reuse-values`, renders neither annotation. Those upgrades leave the pod template, and an `emptyDir` database, as they were.

## Options considered
- Both annotations on by default, as THO-414 first proposed. Rejected: it reverses #407 for every Karpenter customer. Dev's `default` NodePool has no `terminationGracePeriod`, so the collector's node would never finish draining at expiry.
- Both opt-in, matching the console chart. Rejected: it leaves Cluster Autoscaler customers unprotected, although the annotation costs them almost nothing.
- A PDB with `minAvailable: 1` or `maxUnavailable: 0`. Rejected: it blocks every voluntary drain, including node upgrades, which helm-mt1qdfni rules out.
- Documenting `podAnnotations` only. Rejected: the incident showed that nobody sets it unprompted, and Cluster Autoscaler can be covered safely.

## Consequences
- The first upgrade that applies the new default changes the collector pod template, so it recreates the pod once. Without persistence, that loses the stored metrics, as any collector rollout does (helm-b5izcf67). A release that also bumps `thorasVersion` recreates the pod anyway.
- The default pod template now carries one annotation. The chart-version test in `collector_deployment_test.yaml` pins the exact annotation set instead of asserting none, which keeps helm-b5izcf67's guard.
- Karpenter installs stay exposed to consolidation unless they opt in. Dev opts in through `eng-platform-environments`.
