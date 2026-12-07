{{/*
"true" when the telemetry forwarder is deployed. Nil-safe for --reuse-values.
*/}}
{{- define "thoras.telemetryEnabled" -}}
{{- if (.Values.telemetry).enabled -}}true{{- end -}}
{{- end -}}

{{/*
Gateway address split for Fluent Bit's http output, which takes host, port and
uri separately. Fails unless telemetry.endpoint is an https:// URL with a host.
*/}}
{{- define "thoras.telemetryGateway" -}}
{{- $endpoint := (.Values.telemetry).endpoint | default "" | toString -}}
{{- if not $endpoint -}}
{{- fail "telemetry.endpoint is required when telemetry.enabled is true: set it to the HTTPS URL of the Thoras ingest gateway" -}}
{{- end -}}
{{- $u := urlParse $endpoint -}}
{{- if or (ne $u.scheme "https") (not $u.hostname) -}}
{{- fail (printf "telemetry.endpoint must be an https:// URL with a host, got %q" $endpoint) -}}
{{- end -}}
{{- if $u.userinfo -}}
{{- fail "telemetry.endpoint must not carry credentials: the gateway authenticates with telemetry.token" -}}
{{- end -}}
{{- if $u.query -}}
{{- fail (printf "telemetry.endpoint must not have a query string, got %q" $endpoint) -}}
{{- end -}}
{{- /* Any other path gets a 4xx, which Fluent Bit drops without retrying. */ -}}
{{- if not (has $u.path (list "" "/" "/v1/ingest")) -}}
{{- fail (printf "telemetry.endpoint must have no path or the path /v1/ingest, got %q" $u.path) -}}
{{- end -}}
{{- $port := "443" -}}
{{- if regexMatch `:[0-9]+$` $u.host -}}
{{- $port = regexFind `[0-9]+$` $u.host -}}
{{- end -}}
{{- $uri := "/v1/ingest" -}}
{{- if $u.query -}}
{{- $uri = printf "%s?%s" $uri $u.query -}}
{{- end -}}
host: {{ $u.hostname | quote }}
port: {{ $port }}
uri: {{ $uri | quote }}
{{- end -}}

{{/*
Proxy for gateway traffic: telemetry.proxy, else the global HTTPS proxy, else
the global HTTP proxy. Fluent Bit reads only HTTP_PROXY, whatever the target's
scheme, and tunnels HTTPS through it with CONNECT.
*/}}
{{- define "thoras.telemetryProxy" -}}
{{- $proxy := .Values.proxy | default dict -}}
{{- with coalesce (.Values.telemetry).proxy $proxy.httpsProxy $proxy.httpProxy -}}
{{- /* Checked before urlParse, which errors on some scheme-less values. */ -}}
{{- if or (not (regexMatch `^https?://` (toString .))) (not (urlParse (toString .)).hostname) -}}
{{- fail (printf "telemetry needs a proxy URL with an http:// or https:// scheme and a host, got %q: set telemetry.proxy" (toString .)) -}}
{{- end -}}
{{- . -}}
{{- end -}}
{{- end -}}

{{/*
Host and port the forwarder's traffic leaves the pod for: the proxy when one is
set, otherwise the gateway. Used by the network policies.
*/}}
{{- define "thoras.telemetryEgressTarget" -}}
{{- $proxy := include "thoras.telemetryProxy" . -}}
{{- if $proxy -}}
{{- $u := urlParse $proxy -}}
{{- $port := ternary "443" "80" (eq $u.scheme "https") -}}
{{- if regexMatch `:[0-9]+$` $u.host -}}
{{- $port = regexFind `[0-9]+$` $u.host -}}
{{- end -}}
host: {{ $u.hostname | quote }}
port: {{ $port }}
viaProxy: true
{{- else -}}
{{- $gw := include "thoras.telemetryGateway" . | fromYaml -}}
host: {{ $gw.host | quote }}
port: {{ $gw.port }}
viaProxy: false
{{- end -}}
{{- end -}}

{{/*
Fluent Bit configuration. Records are buffered on the filesystem so memory
stays bounded by storage.max_chunks_up whatever the gateway does; once the
queue reaches storage.total_limit_size the oldest chunks are dropped.

The gateway rejects a whole request over 1000 records or 1 MiB with a 4xx,
which Fluent Bit drops without retrying. Each flush sends what arrived since the last one, so the throttle
(about 50 records a second) and the 1M cap on each incoming request, before
and after decompression, keep a burst from turning into a batch that can never
be delivered.
*/}}
{{- define "thoras.telemetryFluentBitConfig" -}}
{{- $t := .Values.telemetry -}}
{{- $gw := include "thoras.telemetryGateway" . | fromYaml -}}
service:
  flush: 5
  grace: 5
  log_level: {{ $t.logLevel | default "info" }}
  storage.path: /buffer
  storage.sync: normal
  storage.max_chunks_up: 8
  storage.backlog.mem_limit: 8M
  scheduler.base: 5
  scheduler.cap: 300
pipeline:
  inputs:
    - name: http
      listen: {{ $t.listen | default "0.0.0.0" | quote }}
      port: {{ $t.containerPort | default 9880 }}
      storage.type: filesystem
      enable_health_endpoint: true
      http_server.buffer_max_size: 1M
      http_server.max_decoded_body_size: 1M
  filters:
    - name: throttle
      match: "*"
      rate: 50
      window: 5
      interval: 1s
  outputs:
    - name: http
      match: "*"
      host: {{ $gw.host | quote }}
      port: {{ $gw.port }}
      uri: {{ $gw.uri | quote }}
      format: json
      json_date_key: false
      compress: gzip
      header: Authorization Bearer ${TELEMETRY_TOKEN}
      tls: on
      tls.verify: on
      tls.vhost: {{ $gw.host | quote }}
      retry_limit: {{ $t.retryLimit | default 60 }}
      storage.total_limit_size: {{ printf "%dM" (int ($t.bufferSizeMB | default 128)) }}
{{- end -}}
