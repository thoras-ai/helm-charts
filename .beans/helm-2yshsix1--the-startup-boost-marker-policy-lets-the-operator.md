---
# helm-2yshsix1
title: The startup boost marker policy lets the operator add the marker
status: accepted
type: decision
tags:
    - startup-boost
decided_at: 2026-12-22
refs:
    - linear:THO-849
    - bean:helm-4627d9vk
    - bean:helm-i9f4flav
    - code:charts/thoras/templates/operator/startup-boost-admission-policy.yaml
    - code:charts/thoras/tests/cpu_startup_boost_pod_patch_test.yaml
created_at: 2026-12-22T05:54:10Z
updated_at: 2026-12-22T05:54:10Z
---

## Context

- helm-4627d9vk fences the operator's pod patches to the `thoras.ai/startup-boost` marker and refuses adding the marker to a pod without one, because nothing in the operator added it.
- The operator now boosts a starting pod in place when the pod webhook did not boost it at admission, as for the first pod of a new workload (THO-849). It writes the marker first and then resizes through `pods/resize`, so a boosted pod is always one the undo sizes back.
- With the add refused, that marker write is Forbidden, no resize is sent, and the pod starts at its unboosted CPU.

## Decision

- The policy no longer refuses adding the marker. Both copies, the release's and the hook's, drop that validation.
- The other three validations stay: a pod patch from the operator's service account is refused when it changes the pod spec, its labels, finalizers or owner references, or any annotation other than the marker.
- The policy still matches only the operator's service account, so no other account gains anything.

## Changes to helm-4627d9vk

- "It also refuses adding the marker to a pod without one" no longer holds.
- The rejected option "Allow any change to the marker, including adding it" is what the policy does now. The rest of helm-4627d9vk stands.
- "The operator patches pods only to remove the marker" no longer holds: it also adds it. The consequence that sentence supports, the gap before a new policy is enforced, is otherwise unchanged.

## Options considered

- Keep the refusal unless a new chart value turns the in-place boost on: rejected. The in-place boost has no flag of its own in the operator, so the value would only decide whether a feature that is already on works.
- Allow the add only on a pod that is not Ready: rejected. The policy sees the pod, but a status check in the fence copies the operator's own rule into the chart, where the two can drift.

## Consequences

- The operator's service account can mark any pod it can patch. A marker changes no resources by itself. It makes the operator's boost undo treat the pod as boosted, which can lower the pod's CPU to Thoras's own plan, never below `lowerbound`, and exempts the pod from parts of sizing until the undo clears it.
- The marker's bound in helm-4627d9vk is unchanged: it is an untrusted hint that never sets a resize target.
- A pod patch must pass both copies. An upgrade that skips hooks leaves the hook copy with the earlier chart's refusal, and the add stays Forbidden until that copy is deleted or a later upgrade runs its hooks.
- "The grant exists only to remove the boost's marker" in helm-i9f4flav no longer holds: the grant also adds it. Its rejection of a second flag stands.
- Charts 5.23.0 through 5.24.0 refuse the add, so the in-place boost needs the first chart release that carries this change.

## Provenance

Stated: THO-849 and helm-4627d9vk. Checked with `helm unittest` only; the policy was not applied to a cluster.
