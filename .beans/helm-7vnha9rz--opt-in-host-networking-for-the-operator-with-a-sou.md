---
# helm-7vnha9rz
title: Opt-in host networking for the operator, with a source-CIDR allowance on the collector
status: accepted
type: decision
tags:
    - chart
    - operator
    - network-policy
    - webhooks
    - security
decided_at: 2026-12-09
refs:
    - linear:THO-425
    - code:charts/thoras/templates/operator/deployment.yaml
    - code:charts/thoras/templates/collector/network-policy.yaml
    - code:charts/thoras/values.yaml
created_at: 2026-12-09T14:52:06Z
updated_at: 2026-12-09T14:52:06Z
---

## Context
On clusters whose control plane reaches node IPs but not pod IPs (EKS with an overlay CNI instead of the VPC CNI), the API server cannot call the operator's admission webhooks, and they fail open. The operator needs an opt-in way to serve them on node IPs.

## Decision
`thorasOperator.hostNetwork.enabled` (default `false`) runs the operator with `hostNetwork: true`. Off, the rendered output is unchanged.

- `dnsPolicy` defaults to `ClusterFirstWithHostNet` so Service names (the TimescaleDB DSN) still resolve; `hostNetwork.dnsPolicy` overrides it.
- Placement relies on host ports: Kubernetes defaults `hostPort` to `containerPort` for host-network pods, so the scheduler already allows one replica per node. No required anti-affinity is added; it would duplicate that check.
- The Deployment uses `maxSurge: 0, maxUnavailable: 1` when on. Default surge would leave the new pod pending whenever every eligible node already runs a replica.
- Webhook (9443) and probe (8081) ports stay fixed: the operator binary hard-codes them, and only the metrics port is configurable. Making them chart values would need a platform change first.
- The collector NetworkPolicy admits the operator on the TimescaleDB port only. The `kubernetes` flavor uses `hostNetwork.sourceCIDRs` and fails the render when the list is empty, because the operator would otherwise lose its database without any error at install time. The `cilium` flavor admits the `host` and `remote-node` entities and ignores the list.

## Options considered
- Exposing the webhook through a NodePort or an external load balancer instead: needs per-cluster infrastructure and changes the webhook Service, which every install shares.
- Admitting node CIDRs on every port of every component: the operator only connects to TimescaleDB in-namespace, so the narrower rule is enough.
- Rendering the CIDR rule only when CIDRs are set, with no failure: an install that forgets them looks healthy until the operator cannot reach its database.

## Consequences
- On overlay CNIs, cross-node traffic from a host-network pod leaves from the node's tunnel address, so `sourceCIDRs` must cover tunnel addresses. Where nodes churn (Karpenter), only the IP pool CIDR keeps working, and it admits every pod on the TimescaleDB port. The README documents the Calico VXLAN case.
- Host networking gives the operator the node's network view and puts it outside pod NetworkPolicies; the namespace needs the Pod Security `privileged` level.
- Cilium does not match node addresses against CIDR rules, so on a Cilium CNI only the `cilium` flavor admits the operator; `sourceCIDRs` is for other CNIs such as Calico.
- Outside the namespace, the operator scrapes workload pods when `featureFlags.enablePrometheusMetricScraping` is on; those requests also come from node addresses, which customer policies must admit.
