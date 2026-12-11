---
# helm-8u6b8bo5
title: Gate the grouping chart surface on featureFlags.enableGrouping; ship its CRD always
status: accepted
type: decision
tags:
    - chart
    - grouping
    - rbac
    - webhooks
decided_at: 2026-12-10
refs:
    - linear:THO-469
    - code:charts/thoras/templates/crd/clusteraiscalegrouping.yaml
    - code:charts/thoras/templates/operator/rbac.yaml
    - code:charts/thoras/templates/operator/webhooks.yaml
    - code:charts/thoras/templates/operator/deployment.yaml
    - code:charts/thoras/values.yaml
created_at: 2026-12-11T03:43:56Z
updated_at: 2026-12-11T03:43:56Z
---

## Context

The operator gains ClusterAIScaleGrouping rules: a group controller that creates one AIScaleTarget per group of labelled bare or Job pods, and pod-webhook resolution of a pod to its group. The operator reads `SERVICE_ENABLE_GROUPING` (default false) and treats the grouping CRD as optional at readiness. The chart has to ship the CRD and the operator's access without changing anything for installs that don't use grouping.

## Decision

- `featureFlags.enableGrouping` (default false) gates every grouping change except the CRDs. When true, the chart sets `SERVICE_ENABLE_GROUPING=true` on the operator, grants it get/list/watch on `clusteraiscalegroupings` and get/patch/update on their status in `thoras-operator-thoras`, and adds a `grouping-validation.thoras.ai` entry to the validating webhook configuration.
- When false, the env var is not rendered at all, so an upgrade with the flag off leaves the operator's pod template unchanged and does not roll it. Stored values without the key render as false.
- With the flag on, `thorasOperator.grouping.maxGroups` (5000) and `.maxCreatesPerMinute` (60) render as `SERVICE_GROUPING_MAX_GROUPS` and `SERVICE_GROUPING_MAX_CREATES_PER_MINUTE`. The defaults equal the operator's built-in ones, and `0` passes through (it removes the cap or the limit). Stored values without `thorasOperator.grouping` render neither variable, so the operator's defaults apply. A null value renders no variable either. Any other value must be a whole number below 1,000,000,000: a fraction, a negative or a larger number fails the render instead of being cut or clamped, and a string with leading zeros reads as decimal.
- The ClusterAIScaleGrouping CRD and the AIScaleTarget `status.group` field always render, from `templates/crd/` like the other CRDs, so a rule can be applied before the flag is turned on.
- The grouping validation webhook fails open (`failurePolicy: Ignore`, 3s) like the other Thoras webhooks. The pod mutating webhook is unchanged: grouping runs inside it and is a no-op while the flag is off.
- Rule access stays a ClusterRole in both RBAC modes, as for the other thoras.ai resources (helm-aa4o0jqe). Pod reads come from the existing workload read rules, so `rbac.namespaces` limits which namespaces can be grouped.
- With the flag on, the same ClusterRole grants get/list/watch on namespaces. Rules match namespace labels and the operator caches namespaces cluster-wide, which a namespaced Role cannot grant when `rbac.namespaces` is set.
- Uninstall keeps the existing pre-delete hook. It stops the operator before its final AIScaleTarget sweep, which removes group ASTs a running group controller recreated during cleanup. Rules carry no finalizers and group ASTs set no `blockOwnerDeletion`, so Helm's removal of the CRD deletes the rules without blocking.

## Options considered

- Always render `SERVICE_ENABLE_GROUPING`, with "false" by default: rejected, it rolls every operator on upgrade for a feature nobody has turned on.
- Gate the CRD on the flag: rejected, turning the flag off would then delete the CRD, every rule, and through owner references every group AST.
- `helm.sh/resource-policy: keep` on the grouping CRD: rejected, it would behave differently from the other CRDs and leave the CRD behind after uninstall. A downgrade to a chart without the CRD still deletes rules and their group ASTs; `charts/thoras/UPGRADE.md` says so.
- Deleting rules before ASTs in `operator uninstall` is left to the platform; the operator stop and final sweep already keep the hook from orphaning or blocking.

## Consequences

- Size: the grouping CRD is 105 KB and the AIScaleTarget CRD 123 KB, both under the 256 KB client-side apply annotation limit. The packaged chart grows from 207 KB to 220 KB, and the rendered manifest from 46 KB to 58 KB gzipped, well under the 1 MiB release Secret limit.
- The DaemonSetAutoscaler CRD in the chart still lags platform (`limit.ratio: infer`); it is not part of this change.
