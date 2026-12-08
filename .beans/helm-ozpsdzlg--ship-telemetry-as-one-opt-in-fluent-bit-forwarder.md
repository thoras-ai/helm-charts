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
updated_at: 2026-12-08T22:00:00Z
decided_at: 2026-12-07
refs:
    - "linear:THO-326"
    - "linear:THO-324"
    - "pr:thoras-ai/platform#5740"
    - "bean:helm-1en0jr5p"
    - "bean:helm-899hp5y5"
    - "bean:helm-fvswe1cx"
    - "bean:helm-um5zax78"
    - "code:charts/thoras/templates/_telemetry.tpl"
    - "code:charts/thoras/templates/telemetry/deployment.yaml"
    - "code:charts/thoras/values.yaml"
---

## Context
THO-326 adds the in-cluster half of the telemetry pipeline. Thoras components will push records to a forwarder in the chart, which sends them to the ingest gateway built in THO-324. Telemetry must never affect Thoras, and must send nothing unless the customer opts in.

## Decision
- `telemetry.enabled` is false by default. When it is off, the chart renders no telemetry objects and the rendered output is unchanged.
- The forwarder is one Fluent Bit Deployment with one replica, not a DaemonSet. It has no host access, no extra privileges and no Kubernetes API token, and it does not tail node logs.
- Records are buffered on an emptyDir. Fluent Bit's queue is capped at `telemetry.bufferSizeMB`; past the cap the oldest chunks are dropped. The emptyDir `sizeLimit` is twice the cap, so the kubelet never evicts the pod for its buffer.
- Memory is bounded by filesystem storage with `storage.max_chunks_up: 8` and `storage.backlog.mem_limit: 8M`.
- Network errors and 5xx responses are retried `telemetry.retryLimit` times (default 60), backing off from 5 seconds to 5 minutes. That covers an outage of roughly two hours.
- The output sets `throttle: on`. A 429, or a 503 with Retry-After, then pauses delivery without using a retry: for at least the Retry-After, which `throttle.cap` does not limit, or for 5 to 300 seconds without one. With `throttle` off, Fluent Bit would treat a 429 as an ordinary retry.
- A 408 is retried like a 5xx. Every other 4xx drops the batch at once; Fluent Bit 5.2.1 `out_http` has no setting to change that.
- Probes use the http input's own `/health`. They report the listener, not delivery, so a gateway outage never restarts the pod.
- The token is never generated, because Thoras issues one per cluster. It resolves through `thoras.secretPlan` as `existing` or `values`, and enabling telemetry without one fails the render.
- `telemetry.endpoint` must be `https://` with no path or `/v1/ingest`, the gateway's only path, and no credentials or query string. Any other path would get a 4xx and lose every batch.
- TLS is always verified against the image's CA bundle, including the gateway's host name (`tls.verify_hostname`, off by default in Fluent Bit). The chart has no custom CA option, so a TLS-intercepting proxy is not supported.
- The gateway rejects a whole request over 5000 records, or over 3 MiB before or after decompression, by default, and those rejections never succeed on retry (platform#5740). A throttle filter drops records past 50 a second averaged over 5 seconds, so a 5 second flush carries about 300 records at most, far under the record limit. The receiver also refuses incoming requests over 1M, before or after decompression.
- Requests are gzipped, which the gateway accepts.
- Fluent Bit reads only `HTTP_PROXY`, whatever the target's scheme. The chart sets it from `telemetry.proxy`, then `proxy.httpsProxy`, then `proxy.httpProxy`.
- The receiver has no authentication. Any pod that can reach the Service can send records, which go out under the cluster's token. Network policies, when on, limit senders to the namespace.
- The receiver tags each record with its request path, and each tag is a separate request per flush. Thoras components post to `/`.
- The forwarder ignores the global `priorityClassName`, so it never preempts other pods unless `telemetry.priorityClassName` is set.
- `telemetry.resources` falls back to its defaults in the template, so a `--reuse-values` upgrade still gets requests and a memory limit.
- The pod receives the global `env`, but not the proxy entries of `thoras.globalEnv`, because Fluent Bit ignores `HTTPS_PROXY`. A proxy URL that isn't a plain http:// or https:// URL fails the render, and the error leaves the URL out because it may carry credentials.
- Proxy credentials need an `https://` proxy, because Fluent Bit sends them before the gateway's TLS starts. They also need `telemetry.logLevel`, and any `FLB_LOG_LEVEL` in the global `env`, at `info` or lower in any letter case; an `FLB_LOG_LEVEL` set with `valueFrom` can't be checked and is refused, because Fluent Bit 5.2.1 logs the proxy URL and password at `debug`. Either violation fails the render.
- When `NO_PROXY` is exactly `*` or one of its entries equals the gateway host, Fluent Bit connects directly, and the network policies allow the gateway instead of the proxy.
- Network policies allow ingress from the namespace and egress only to DNS and the gateway, or the proxy when one is set. The `kubernetes` flavor allows the port to `telemetry.egressCidrs`, default any IPv4 or IPv6 address. The `cilium` flavor matches the host with `toFQDNs` and uses the CIDRs only when the host is an IP.
- `telemetry.enabled` with `fips.enabled` fails the render.

## Options considered
- DaemonSet: rejected in THO-326. It needs host access and grows with node count.
- A PVC for the buffer: rejected. It needs a storage class, and the emptyDir already survives container restarts, which covers a gateway outage.
- Unlimited retries: rejected. An outage longer than the buffer would still drop data, and the gateway asks for a finite limit.
- Inheriting the global `priorityClassName`, as other components do: rejected, because a high global class would let the forwarder preempt workloads.
- A custom CA option: not added. No customer requirement for one is recorded.
- Health checks tied to output errors (`health_check` in the service section): rejected, because a gateway outage would restart the pod.
- Falling back to a non-FIPS image under `fips.enabled`: rejected, following helm-1en0jr5p.

## Consequences
- A long Retry-After from the gateway holds all delivery for that long; records keep buffering meanwhile.
- Data is lost when the pod is deleted or rescheduled, and when an outage outlasts the retries or the buffer.
- An outage that answers 4xx, such as a load balancer returning 403 or 404, drops every batch at once. The gateway answers 5xx or 503 during maintenance to avoid this.
- The Fluent Bit image is third party and pulled from `cr.fluentbit.io`, not the Thoras registry. Customers that can't reach it mirror it with `telemetry.image`.
- A burst past the throttle loses records.
- Nothing limits the send rate. Each URL path is a separate tag and request per flush, and a backlog is retried in bulk after an outage, so the gateway's 60 requests a minute can be exceeded. Its 429s wait for Retry-After.
- With the `cilium` flavor, an in-cluster proxy needs `telemetry.extraEgressRules`, because `toFQDNs` doesn't match in-cluster endpoints.
- A revoked or wrong token gets 401, which drops each batch at once. With config-controller off, a changed token needs a manual restart of the forwarder.
- `NO_PROXY` entries match whole host names only.
- The chart needs Fluent Bit 5.2 or later, for the input health endpoint and the output `throttle` setting.
- Fluent Bit has no setting to cap the bytes in an outgoing request; a chunk closes near 2 MB. A chunk that grows past 3 MiB as JSON gets the gateway's 413, which drops it. JSON escaping can make a record up to six times larger, so a chunk well under 2 MB can still exceed the limit.
- Proxy credentials appear in the Deployment's `HTTP_PROXY` value, as the global proxy settings do on every Thoras component.
- The `kubernetes` flavor can't restrict egress to the gateway's host name.
- The listener binds `0.0.0.0` by default. IPv6-only clusters, and dual-stack clusters whose pods use IPv6 first, set `telemetry.listen: "::"`.

## Provenance
Stated: THO-326 sets the Deployment, off by default, no host access, buffering with retry, drop when full, and the NetworkPolicy scope. The gateway path, request limits, gzip support and which statuses never succeed on retry come from platform#5740. Fluent Bit's proxy, buffering, retry, tagging and health behaviour comes from its documentation and the v5.2.1 source (`plugins/out_http/http.c`, `plugins/in_http/http_prot.c`, `src/flb_upstream.c`, `src/flb_output.c`, `src/flb_http_client.c`, `src/flb_input_chunk.c`).
Inferred: the six-times bound on JSON escaping, from `\u00XX` for a control byte; the retry, buffer, memory and throttle numbers, the PVC, health-check, priority class and CA choices, the FIPS refusal and the `0.0.0.0` default were chosen in this change.
