---
# helm-hlbg4umi
title: The template reconcile alert is opt-in through prometheusRule.enabled alone
status: accepted
type: decision
tags:
    - templates
    - monitoring
decided_at: 2026-12-24
refs:
    - linear:THO-536
    - bean:helm-hym9whe0
created_at: 2026-12-24T15:19:16Z
updated_at: 2026-12-24T15:19:16Z
---

The chart ships an alert, `ThorasTemplateReconcileStale`, for a ClusterAIScaleTemplate whose last successful reconcile is too old. It is its own `PrometheusRule` (`thoras-templates`, `templates/operator/template-prometheus-rule.yaml`) and renders when `prometheusRule.enabled` is true (default false).

## Why
- `prometheusRule.enabled` is the only gate. The grouping alerts also need `featureFlags.enableGrouping` because their metrics exist only with it (helm-hym9whe0). The operator always exports `thoras_operator_template_last_success_timestamp_seconds`, so this alert needs no feature flag.
- It is a separate object from `thoras-grouping`, so turning grouping off does not remove it.

## Threshold
- `prometheusRule.templates.lastSuccessAgeSeconds`, default 1800, with `for: 10m`.
- A healthy template reconciles again 10 to 11 minutes after a pass ends, so its last success is at most about 11 minutes plus one pass old. 1800 leaves room for a pass of about 19 minutes.
- The metric is 0 for a template that has never reconciled successfully, so it alerts 10 minutes after the template appears. A first pass that takes longer than that, including its wait for other templates, alerts until it finishes.
- A threshold set to 0 is kept, not replaced by the default. A negative or non-numeric threshold fails the render, because `30m` would otherwise become 0 and alert on every template.
- `max by (template)` counts a template once, since every operator replica reports it.

## Consequences
- An install that already sets `prometheusRule.enabled` gets this alert on upgrade.
- It fires for a template that keeps failing as well as for a stalled controller. A template whose `includedNamespaces` names a missing namespace is one that keeps failing.
- An operator image without the metric gives the alert nothing to evaluate, so it never fires.
- It does not fire while no operator pod is up, because the metric is then missing.

## Rejected
- Adding the rule to `thoras-grouping`: it would render only with grouping on.
- A separate toggle: the rule needs nothing beyond what `prometheusRule.enabled` already requires.
- An `absent()` alert for a missing metric: a cluster with no templates has no series either.
