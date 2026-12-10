---
# helm-b5izcf67
title: Keep the collector pod template free of the chart version
status: accepted
type: decision
tags:
    - chart
    - collector
    - timescaledb
    - data-loss
    - upgrade
decided_at: 2026-12-09
refs:
    - "issue:thoras-ai/platform#5764"
    - code:charts/thoras/templates/collector/deployment.yaml
    - code:charts/thoras/tests/collector_deployment_test.yaml
    - pr:thoras-ai/helm-charts#1017
created_at: 2026-12-09T21:43:53Z
updated_at: 2026-12-09T21:43:53Z
---

## Context
The metrics collector runs blob-service and, by default, the bundled TimescaleDB on an `emptyDir`, under the `Recreate` strategy (see helm-zl83osgp). Any change to its pod template replaces the pod and, with `metricsCollector.persistence.enabled` off, deletes every stored metric. The blob-service container carried `SERVICE_CHART_VERSION: {{ .Chart.Version }}`, so every chart release changed the pod template, including chart-only releases with no image or setting change. A 5.18.0 → 5.19.0 upgrade on minikube recreated the collector and lost a row written before it.

## Decision
- The collector pod template carries nothing derived from the chart version. A chart-only release leaves the collector pod running and its data in place.
- `SERVICE_CHART_VERSION` and `SERVICE_PLATFORM_VERSION` are removed from blob-service: it doesn't embed platform `cmd.VersionOptions`, so it never read them.
- A unit test renders the collector at a distinctive chart version and asserts no container env carries it, and pins the pod template's labels and the absence of annotations, so a label or annotation built from the chart version fails the test.
- The operator, API server, worker and config controller keep `SERVICE_CHART_VERSION`: they report it (cluster sync, diagnostics, Slack cards), and a restart on a chart release costs them nothing.

## Options considered
- Pass the chart version through a ConfigMap read at runtime. Rejected: blob-service has no use for the value, so this adds a resource and a read for nothing.
- Turn persistence on by default. Rejected here: it needs a StorageClass and changes install requirements; it is a separate decision. It also doesn't stop needless restarts.
- Keep `SERVICE_PLATFORM_VERSION`. Harmless, since `thorasVersion` changes the image anyway, but it is unread and invites copying the chart version back next to it.

## Consequences
- The first upgrade to a chart with this change still recreates the collector, because removing the variables changes the pod template. Later chart-only releases don't.
- A release that changes `thorasVersion` or the TimescaleDB image still recreates the collector and, without persistence, still loses data. That remains the tradeoff in helm-zl83osgp.
- If blob-service ever needs the chart version, it has to come from somewhere that doesn't change the pod template.
