---
# helm-4627d9vk
title: The operator's pod patch for the startup boost marker is granted with the boost flag and fenced by a ValidatingAdmissionPolicy
status: accepted
type: decision
tags:
    - startup-boost
decided_at: 2026-12-18
refs:
    - linear:THO-625
    - commit:ad518d9
    - commit:aa9c6c7
    - code:charts/thoras/templates/operator/startup-boost-admission-policy.yaml
    - code:charts/thoras/templates/operator/rbac.yaml
    - code:charts/thoras/tests/cpu_startup_boost_pod_patch_test.yaml
created_at: 2026-12-18T15:00:58Z
updated_at: 2026-12-19T01:16:50Z
---

## Context

- The startup boost undo in the operator removes the `thoras.ai/startup-boost` marker when a boost ends, which needs `patch` on pods (THO-625).
- The platform decision this implements: patch on pods only with the boost flag, only for the service account that runs the undo, fenced by a ValidatingAdmissionPolicy that lets its pod patches change only the marker.

## Decision

- With `featureFlags.enableCpuStartupBoost` on, the `thoras-operator` role grants `patch` on pods. It is part of the role `rbac.namespaces` fans out, so it follows that scoping. The worker and API server never get it.
- The `thoras-operator-startup-boost-marker` ValidatingAdmissionPolicy and its binding render only with the flag on.
- It matches pod UPDATEs (patches arrive as updates) on the main resource and `pods/status`, and only requests from the operator's service account, matched by username. `pods/status` is included because the operator's existing `*/status` grant reaches it and the pod status strategy keeps metadata changes; the operator never writes pod status. The validations check metadata and spec only, not pod status. `pods/resize` is not matched. Decided 2026-12-18.
- It refuses a patch that changes the pod spec, labels, finalizers, owner references, or any annotation except the marker.
- It also refuses adding the marker to a pod without one, so the operator's patch right cannot mark an unmarked pod.
- It allows any change to an existing marker's value. The undo needs that: in a pod whose containers' boosts end at different times, it clears the finished containers' entries and writes the remaining JSON back.
- A rewritten value stays within the marker's bound: the marker is an untrusted hint that never sets a resize target, so a rewrite can at most delay CPU correction until the undo runs or lower CPU to Thoras's own plan, never below `lowerbound`, and never restarts a container.
- The policy and its binding are `pre-install,pre-upgrade` hooks (weights -10 and -9) with `before-hook-creation`, so Helm applies them before the release's other resources, including the role that grants the patch. A failed hook stops the upgrade before the grant. Decided 2026-12-18.
- The binding needs no account of its own: the policy's match condition and the operator's role bindings both read `thorasOperator.serviceAccount.name`, and a unit test renders both with a renamed account.
- `failurePolicy: Fail` and `validationActions: [Deny]`. Each validation answers `Forbidden`, which the operator handles as it does a missing grant: it leaves the marker and goes on with the pass. An `Invalid` answer would fail the pass and requeue it with backoff, for example when another admission webhook changes the pod in the same update.
- With the flag on, the render fails with a message naming Kubernetes 1.30 unless `.Capabilities.APIVersions` lists `admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy` or `.Capabilities.KubeVersion` is 1.30 or newer. `helm template` without cluster API versions lists no kinds, so the version check keeps offline and GitOps renders working with Helm 3.15 or newer, whose default version is 1.30 or later, except Helm 4.0.0, which defaults to 1.20 (older Helm and 4.0.0 need `--kube-version`); a live cluster before 1.30 lists no such kind and reports its own version. Decided 2026-12-18.

## Options considered

- Allow any change to the marker, including adding it: rejected. Nothing in the operator adds it, and a marker on a pod exempts it from parts of sizing.
- Allow only removing the marker or leaving it unchanged: rejected. It refuses the undo's partial clear in multi-container pods, so a finished container's entry would stay until its last sibling's boost ends.
- No capability check, failing on the unknown kind at install: rejected. The error names neither the flag nor the version it needs.
- Check `.Capabilities.APIVersions` alone: rejected. `helm template` without cluster API versions would fail every offline render with the flag on.
- A separate ClusterRole for the pod patch: rejected. Adding the rule to the existing operator role keeps `rbac.namespaces` scoping without a second fan-out.

## Consequences

- Turning the flag off removes the grant; the operator then leaves markers in place, which the platform treats as inert.
- Helm does not delete hooks, so the policy and binding stay after the flag is turned off or the chart is uninstalled. They match only the operator's account, which then has no pod patch grant, so they refuse nothing it can do. Removing them is a manual `kubectl delete`. Accepted over a fence that can lag the grant.
- An upgrade that turns the flag on and fails after the hooks leaves the fence in place (checked on a Kubernetes 1.33 minikube with Helm 4.3.3: the policy and binding were created before the role's grant, and an upgrade failing in the main resources left the fence without the grant).
- `before-hook-creation` deletes and recreates the policy and binding on every upgrade, while the previous release's grant is still active, so the fence is absent for the moment between the delete and the create, plus the API server's policy sync.
- Renaming the operator's account moves the policy's match in the hooks, before the role bindings move the grant in the main resources, so the old account keeps the grant unfenced until the bindings are applied.
- The policy's name is fixed and cluster-scoped, and hooks get no Helm ownership check. A second Thoras release in another namespace with the flag on replaces it in its hooks, matching its own operator account, before its install fails on the operator's cluster-scoped roles; one Thoras release per cluster is assumed.
- `helm template` renders the hooks as ordinary manifests. Argo CD runs them as `PreSync` hooks, ordered by hook weight, before the sync that applies the role. A pipeline that renders with `--no-hooks` drops the policy and binding, and one that applies everything in a single `kubectl apply` gives no order between the policy and the grant.

## Provenance

Stated: THO-625, THO-621. Checked on a Kubernetes 1.37 minikube: the operator's service account could remove or shrink the marker and was refused for label, annotation, finalizer, image and marker-add changes.
