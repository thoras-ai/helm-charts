---
# helm-fq6fzwp4
title: Pause-state migration hook reaches the API server without cluster DNS
status: accepted
type: decision
tags:
    - chart
    - hooks
    - availability
decided_at: 2026-12-10
refs:
    - linear:THO-443
    - pr:thoras-ai/helm-charts#1027
    - code:charts/thoras/templates/operator/pause-state-migration.yaml
created_at: 2026-12-10T08:17:12Z
updated_at: 2026-12-10T08:17:12Z
---

## Context
The pause-state migration is a pre-install and pre-upgrade hook, so it can run on a cluster that was just created. Its curl called `kubernetes.default.svc` once per pod. Until CoreDNS was up the lookup failed on both `backoffLimit: 1` attempts, and `helm install` failed.

## Decision
- The curl (non-FIPS) path addresses the API server by `KUBERNETES_SERVICE_HOST` and `KUBERNETES_SERVICE_PORT`, as client-go's in-cluster config does. The hook does not depend on cluster DNS.
- curl retries transport errors and 408/429/5xx (`--retry-all-errors` without `--fail`). Other HTTP statuses, including 401, 403 and 409, fail at once.
- Each pod gives up within 30s (`--max-time 10`, `--retry-max-time 17`, which leaves room for the 3s `--retry-delay` before a last transfer), the same per-pod cap as the single 30s attempt it replaces, so both attempts fit inside the existing `activeDeadlineSeconds: 120` with room for scheduling and image pull. `backoffLimit` and the deadline are unchanged.
- The FIPS path (`/app/operator migrate-pause-state`) keeps one attempt per pod under a 30s context. It already uses the in-cluster config, so it never depended on DNS; it now retries less than the curl path does.

## Options considered
- Retry the DNS name in a loop: still needs DNS before the deadline, and adds a failure mode the API address doesn't have.
- An init container that waits for DNS: more moving parts for a dependency the hook doesn't need.
- Raise `backoffLimit` or `activeDeadlineSeconds`: lengthens how long a failing install hangs, which the bounded-hooks decision avoids.

## Consequences
- A cluster that injects a hostname into `KUBERNETES_SERVICE_HOST` brings DNS back for this hook, as it does for every client-go pod.
- With `proxy.httpsProxy` set, `noProxy` has to cover the service IP, as it already must for the operator.
