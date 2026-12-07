---
# helm-ozpsdzlg
title: "Ship telemetry as one opt-in Fluent Bit forwarder that drops data before it affects Thoras"
status: accepted
type: decision
tags:
    - chart
    - telemetry
    - fluent-bit
    - safety
    - network-policy
    - fips
created_at: 2026-12-07T19:45:50Z
updated_at: 2026-12-07T19:45:50Z
decided_at: 2026-12-07
refs:
    - "linear:THO-326"
    - "linear:THO-324"
    - "pr:thoras-ai/platform#5740"
    - "code:charts/thoras/templates/_telemetry.tpl"
    - "code:charts/thoras/templates/telemetry/deployment.yaml"
    - "code:charts/thoras/values.yaml"
---

## Context
THO-326 adds the in-cluster half of the telemetry pipeline. Thoras components push records to a forwarder in the chart, which sends them to the ingest gateway built in THO-324. Telemetry must never affect Thoras, and must send nothing unless the customer opts in.

## Decision
- `telemetry.enabled` is false by default. When it is off, the chart renders no telemetry objects and the rendered output is unchanged.
- The forwarder is one Fluent Bit Deployment with one replica, not a DaemonSet. It has no host access, no extra privileges and no Kubernetes API token, and it does not tail node logs.
- Records are buffered on an emptyDir. Fluent Bit's queue is capped at `telemetry.bufferSizeMB`; past the cap the oldest chunks are dropped. The emptyDir `sizeLimit` is twice the cap, so the kubelet never evicts the pod for its buffer.
- Memory is bounded by filesystem storage with `storage.max_chunks_up: 8`, whatever the gateway does.
- Each batch is retried `telemetry.retryLimit` times (default 60), backing off from 5 seconds to 5 minutes. That covers a gateway outage of roughly two hours.
- Probes use the http input's own `/health`. They report the listener, not delivery, so a gateway outage never restarts the pod.
- The token is never generated, because Thoras issues one per cluster. It resolves through `thoras.secretPlan` as `existing` or `values`, and enabling telemetry without one fails the render.
- `telemetry.endpoint` must be `https://`. TLS is verified. A URL without a path sends to `/v1/ingest`, the gateway's only path.
- The gateway rejects a whole request over 1000 records or 1 MiB, and those rejections never succeed on retry (platform#5740). A throttle filter drops records past 50 a second averaged over 5 seconds, so a 5 second flush carries about 300 records at most. The receiver also refuses incoming requests over 1M, before or after decompression.
- Requests are gzipped, which the gateway accepts.
- Fluent Bit reads only `HTTP_PROXY`, whatever the target's scheme. The chart sets it from `telemetry.proxy`, then `proxy.httpsProxy`, then `proxy.httpProxy`.
- The pod receives the global `env`, but not the proxy entries of `thoras.globalEnv`, because Fluent Bit ignores `HTTPS_PROXY`. A proxy URL without an http:// or https:// scheme fails the render.
- Network policies allow ingress from the namespace and egress only to DNS and the gateway, or the proxy when one is set. The `kubernetes` flavor allows the port to `telemetry.egressCidrs`, default any address. The `cilium` flavor matches the host with `toFQDNs` and uses the CIDRs only when the host is an IP.
- `telemetry.enabled` with `fips.enabled` fails the render.

## Options considered
- DaemonSet: rejected in THO-326. It needs host access and grows with node count.
- A PVC for the buffer: rejected. It needs a storage class, and the emptyDir already survives container restarts, which covers a gateway outage.
- Unlimited retries: rejected. A batch the gateway always rejects would sit in the buffer until evicted. The finite limit drops it after about two hours.
- Health checks tied to output errors (`health_check` in the service section): rejected, because a gateway outage would restart the pod.
- Falling back to a non-FIPS image under `fips.enabled`: rejected, following helm-1en0jr5p.

## Consequences
- Data is lost when the pod is deleted or rescheduled, and when an outage outlasts the retries or the buffer.
- The Fluent Bit image is third party and pulled from `cr.fluentbit.io`, not the Thoras registry. Customers that can't reach it mirror it with `telemetry.image`.
- A burst past the throttle loses records. Records averaging over about 3 KB can still make a batch exceed 1 MiB, which the gateway then rejects on every retry until the retries run out.
- Nothing limits the send rate. Each URL path is a separate tag and request per flush, and a backlog is retried in bulk after an outage, so the gateway's 60 requests a minute can be exceeded. Its 429s are retried with backoff and count against the retry limit.
- With the `cilium` flavor, an in-cluster proxy needs `telemetry.extraEgressRules`, because `toFQDNs` doesn't match in-cluster endpoints.
- A revoked token is rejected on every retry, so data queued at revocation is held until the retries run out, then dropped.
- The chart needs Fluent Bit 5.0.4 or later for the input health endpoint.
- The `kubernetes` flavor can't restrict egress to the gateway's host name.
- The listener binds `0.0.0.0` by default; IPv6-only clusters set `telemetry.listen: "::"`.

## Provenance
Stated: THO-326 sets the Deployment, off by default, no host access, buffering with retry, drop when full, and the NetworkPolicy scope. The gateway path, request limits, gzip support and which statuses never succeed on retry come from platform#5740. Fluent Bit's proxy, buffering and health behaviour comes from its documentation.
Inferred: the retry, buffer, memory and throttle numbers, the PVC and health-check alternatives, the FIPS refusal and the `0.0.0.0` default were chosen in this change.
