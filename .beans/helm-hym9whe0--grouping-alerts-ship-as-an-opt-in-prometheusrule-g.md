---
# helm-hym9whe0
title: Grouping alerts ship as an opt-in PrometheusRule gated on the grouping flag
status: accepted
type: decision
tags:
    - grouping
    - monitoring
decided_at: 2026-12-10
refs:
    - linear:THO-487
created_at: 2026-12-11T06:11:07Z
updated_at: 2026-12-11T06:11:07Z
---

The chart ships the grouping rollout alerts as one `PrometheusRule` (`thoras-grouping`, `templates/operator/grouping-prometheus-rule.yaml`). It renders only when both `prometheusRule.enabled` (new, default false) and `featureFlags.enableGrouping` are true, so no existing install renders anything new. The Grafana dashboard ships as an importable JSON file in the customer docs, next to the existing Thoras dashboard, with a page that maps each alert to its rollback step.

## Why
- The chart had no alerting resource; the only monitoring pattern was the opt-in `serviceMonitor` block for Prometheus Operator users. A `PrometheusRule` behind its own toggle follows that pattern and needs no new dependency.
- The grouping metrics exist only while the flag is on, so rules without the flag would never fire.
- Customer dashboards already ship as a docs download; the chart ships no dashboards (no Grafana sidecar ConfigMaps), so adding one would be a new pattern.

## Thresholds (defaults; values under `prometheusRule.grouping`)
No customer baseline exists yet. Defaults are the conservative starting points from the project's customer-risk review, meant for the first rule in recommendation mode, to be tightened per rollout stage:
- p99 pod admission latency > 1s for 10m: a third of the webhook's 3s fail-open timeout.
- Admission timeouts plus `failed/error` > 1% of pod admissions for 10m. `failed` with a suggestion reason (missing, stale, invalid) is not an error and is excluded.
- Any grouping evaluation error or 50ms budget overrun for 10m.
- Any grouped-pod OOM kill per rule per hour (`oomKillsPerHour: 0`); raise it to the measured baseline.
- Any grouped pod Pending and unschedulable for 5m.
- 90% of a rule's `maxGroups`, or of the operator-wide cap, for 15m; any pod unassigned for cap, rate limit, name conflict or over-long value.
- More than 30 group creates or deletes a minute per rule (half the operator's default 60/min per-rule create limit), averaged over 15m, for 10m.
- p95 age of retained recommendations used at admission > 7 days, severity `info` (the default 720h retention allows use up to 22.5 days).
- A threshold set to 0 is kept, not replaced by its default.
- The operator-wide cap alert counts each rule's groups once (`max by (rule)`), since every operator replica reports the gauge.
- `prometheusRule.alertLabels` cannot set `severity`, `rule` or `reason`: each alert sets its severity, and `rule` and `reason` tell alert instances apart.

## Rejected
- A generic `prometheusRule` gated only on its own toggle: would render rules for metrics that do not exist when grouping is off.
- A dashboard ConfigMap with a Grafana sidecar label in the chart: no existing pattern, and it assumes a sidecar the customer may not run.
- Alerts on the API server's `apiserver_admission_webhook_*` metrics: not every customer scrapes the API server; the docs page lists them instead.
