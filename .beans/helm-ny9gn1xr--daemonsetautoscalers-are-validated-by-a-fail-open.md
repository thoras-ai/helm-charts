---
# helm-ny9gn1xr
title: DaemonSetAutoscalers are validated by a fail-open webhook in validation.thoras.ai
status: accepted
type: decision
tags:
    - chart
    - operator
    - webhooks
decided_at: 2026-12-11
refs:
    - linear:THO-503
    - linear:THO-504
    - code:charts/thoras/templates/operator/webhooks.yaml
    - code:charts/thoras/templates/crd/daemonsetautoscaler.yaml
created_at: 2026-12-11T15:15:32Z
updated_at: 2026-12-11T15:15:32Z
---

## Context
The operator validates DaemonSetAutoscaler limit settings the same way it validates AIScaleTargets: `limit.ratio` above 0 and at most 100, `limit.min` positive, `limit.max_original_ratio` from 1 to 1000, and no `keep_limit` together with `limit`. Before this the chart registered no webhook for DaemonSetAutoscalers, so a DaemonSetAutoscaler with `keep_limit` and `limit` was accepted and `keep_limit` won. The CRD patterns bound quoted ratios only; an unquoted ratio is an integer and skips them.

## Decision
- `validation.thoras.ai` gets `dsa-validation.thoras.ai` on `CREATE` and `UPDATE` of `daemonsetautoscalers`, at `/validate-thoras-ai-v1-daemonsetautoscaler`.
- It is always rendered, like the AST webhook. It is not behind a flag, since DaemonSetAutoscalers are not a preview feature.
- It uses `failurePolicy: Ignore` and `timeoutSeconds: 3`, like every Thoras webhook. An operator image without the handler, or an unavailable operator, admits the object.
- It uses `thorasOperator.webhooks.namespaceSelector`, so DaemonSetAutoscalers in excluded namespaces (`kube-system` by default) are not validated, as AIScaleTargets there are not.
- The CRDs cap a quoted `limit.ratio` at 100.

## Options considered
- A separate `ValidatingWebhookConfiguration`: rejected; the AST, scale and grouping webhooks share `validation.thoras.ai`.
- No `namespaceSelector`, so `kube-system` DaemonSetAutoscalers are validated too: rejected; every namespaced Thoras webhook shares the selector, so changing its scope is a separate decision for all of them.

## Consequences
- A DaemonSetAutoscaler update that leaves an invalid limit setting in place is rejected until the setting is fixed.
