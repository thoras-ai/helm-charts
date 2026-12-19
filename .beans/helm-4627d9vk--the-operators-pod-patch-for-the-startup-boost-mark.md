---
# helm-4627d9vk
title: The operator's pod patch for the startup boost marker is granted with the boost flag and fenced by a ValidatingAdmissionPolicy
status: accepted
type: decision
priority: normal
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
updated_at: 2026-12-19T01:54:15Z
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
- Two copies of the policy and binding fence the patch. Decided 2026-12-18, replacing hooks alone.
  - `thoras-operator-startup-boost-marker` is an ordinary release resource, updated in place on upgrade and never deleted while the grant stands.
  - `thoras-operator-startup-boost-marker-hook` is a `pre-install,pre-upgrade` hook (weights -10 and -9) with `before-hook-creation`, so a first install or an upgrade that turns the flag on is fenced before the role that grants the patch is applied. A failed hook stops the upgrade before the grant.
  - The release copy records the account it matches in a `thoras.ai/operator-username` annotation. The hook copy matches the account in `thorasOperator.serviceAccount.name`, the account the release copy recorded, and the service accounts on the `thoras-operator` ClusterRoleBinding, read with `lookup`. Renaming the account then keeps the old one fenced until the bindings move the grant, including in a namespace dropped from `rbac.namespaces` in the same upgrade. With no lookup result, as in `helm template` or a first install, it matches the configured account only.
  - The previous account is read only from those cluster-scoped objects, not from RoleBindings named `thoras-operator`: a namespace admin can create one naming any service account, which would put that account under the fence cluster-wide.
- The release copy's match condition and the operator's role bindings both read `thorasOperator.serviceAccount.name`, and a unit test renders both with a renamed account.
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
- Helm removes the release copy with the flag or the chart, but does not delete hooks, so the hook copy stays after the flag is turned off or the chart is uninstalled. It matches only operator accounts, which then have no pod patch grant, so it refuses nothing they can do. Removing it is a manual `kubectl delete`. Accepted over a fence that can lag the grant.
- `before-hook-creation` deletes and recreates the hook copy on every upgrade; the release copy fences the account meanwhile.
- The API server enforces a new policy once its policy sync picks it up, and Helm does not wait for that after creating the hook copy. On a first install or enabling upgrade the grant can therefore be active before the fence, for up to that sync interval. The operator patches pods only to remove the marker, so the gap matters only to someone holding the operator's token at that moment. Accepted over a wait Job in the hooks.
- Checked on a Kubernetes 1.33 minikube with Helm 4.3.3: on install the hook copy was created before the role's grant and the release copy after it; an upgrade that turned the flag on and failed in the main resources left the hook copy without the grant; a rename to another account fenced both accounts in the hook copy and the new one in the release copy; turning the flag off removed the grant and the release copy and left the hook copy.
- Both copies have fixed cluster-scoped names. A second Thoras release in another namespace with the flag on replaces the hook copy, matching its own operator account and the accounts the first release's policy copy and ClusterRoleBinding name, then fails on the release copy's Helm ownership check; the first release's copy still fences its operator. One Thoras release per cluster is assumed.
- `helm template` renders both copies as ordinary manifests, with the hook copy matching the configured account only. Argo CD runs the hook copy as a `PreSync` hook, ordered by hook weight, before the sync that applies the role. A pipeline that renders with `--no-hooks` keeps only the release copy, which a single `kubectl apply` applies with no order against the grant.

## Provenance

Stated: THO-625, THO-621. Checked on a Kubernetes 1.37 minikube: the operator's service account could remove or shrink the marker and was refused for label, annotation, finalizer, image and marker-add changes.
