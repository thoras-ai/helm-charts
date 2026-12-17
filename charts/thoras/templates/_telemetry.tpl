{{/*
"true" when the telemetry forwarder is deployed. Nil-safe for --reuse-values.
*/}}
{{- define "thoras.telemetryEnabled" -}}
{{- if (.Values.telemetry).enabled -}}true{{- end -}}
{{- end -}}

{{/*
SERVICE_TELEMETRY_URL for a Thoras component that sends records to the
forwarder: the platform's alert and error events. Empty output when telemetry
is off, so the component sends nothing.
*/}}
{{- define "thoras.telemetryEnv" -}}
{{- if include "thoras.telemetryEnabled" . -}}
- name: SERVICE_TELEMETRY_URL
  value: "http://thoras-telemetry:{{ .Values.telemetry.port | default 80 }}"
{{- end }}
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
host: {{ $u.hostname | quote }}
port: {{ $port }}
uri: "/v1/ingest"
{{- end -}}

{{/*
Proxy for gateway traffic: telemetry.proxy, else the global HTTPS proxy, else
the global HTTP proxy. Fluent Bit reads only HTTP_PROXY, whatever the target's
scheme, and tunnels HTTPS through it with CONNECT.
*/}}
{{- define "thoras.telemetryProxy" -}}
{{- $root := . -}}
{{- $proxy := .Values.proxy | default dict -}}
{{- with coalesce (.Values.telemetry).proxy $proxy.httpsProxy $proxy.httpProxy -}}
{{- /* Checked strictly before urlParse, whose parse errors quote the whole
       URL, credentials included. */ -}}
{{- if not (regexMatch `^https?://(([A-Za-z0-9._~!$&'()*+,;=:-]|%[0-9A-Fa-f]{2})+@)?([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]+)?/?$` (toString .)) -}}
{{- /* The URL is left out of the message: it may carry credentials. */ -}}
{{- fail "telemetry needs a proxy URL with an http:// or https:// scheme and a host: set telemetry.proxy" -}}
{{- end -}}
{{- /* Fluent Bit sends proxy credentials before the gateway's TLS starts, and
       logs them in clear at debug and trace. */ -}}
{{- $u := urlParse (toString .) -}}
{{- if and $u.userinfo (ne $u.scheme "https") -}}
{{- fail "telemetry needs an https:// proxy URL to send proxy credentials: over http:// they cross the network in clear. Set telemetry.proxy" -}}
{{- end -}}
{{- $levels := list (($root.Values.telemetry).logLevel | default "info") -}}
{{- $levelFromRef := false -}}
{{- range $root.Values.env -}}
{{- if eq (toString .name) "FLB_LOG_LEVEL" -}}
{{- if .valueFrom -}}{{- $levelFromRef = true -}}{{- else -}}{{- $levels = append $levels (toString .value) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if and $u.userinfo $levelFromRef -}}
{{- fail "FLB_LOG_LEVEL in env uses valueFrom, so its level can't be checked: set it as a literal value while the telemetry proxy URL carries credentials" -}}
{{- end -}}
{{- $verbose := false -}}
{{- range $levels -}}
{{- if has (lower (toString .)) (list "debug" "trace") -}}{{- $verbose = true -}}{{- end -}}
{{- end -}}
{{- if and $u.userinfo $verbose -}}
{{- fail "telemetry.logLevel debug and trace write the proxy credentials to the log: use info or lower while the proxy URL carries credentials" -}}
{{- end -}}
{{- . -}}
{{- end -}}
{{- end -}}

{{/*
"true" when Fluent Bit sends to the gateway directly despite a proxy: it skips
the proxy when NO_PROXY is exactly "*" or one of its entries equals the whole
host name.
*/}}
{{- define "thoras.telemetryBypassesProxy" -}}
{{- $noProxy := coalesce (.Values.telemetry).noProxy (.Values.proxy | default dict).noProxy -}}
{{- /* Fluent Bit compares the whole value to "*" exactly, and trims only
       spaces from each listed entry. */ -}}
{{- if eq (toString $noProxy) "*" -}}
true
{{- else if $noProxy -}}
{{- $host := (include "thoras.telemetryGateway" . | fromYaml).host -}}
{{- range splitList "," (toString $noProxy) -}}
{{- if eq (trimAll " " .) $host -}}true{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Host and port the forwarder's traffic leaves the pod for: the proxy when Fluent
Bit uses one, otherwise the gateway. Used by the network policies.
*/}}
{{- define "thoras.telemetryEgressTarget" -}}
{{- $proxy := include "thoras.telemetryProxy" . -}}
{{- if and $proxy (not (include "thoras.telemetryBypassesProxy" .)) -}}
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

The gateway rejects a whole request over 5000 records or 3 MiB by default
with a 4xx, which Fluent Bit drops without retrying. Each flush sends what
arrived since the last one. The throttle caps the record count, at about 50 a
second, and the 1M cap applies to each incoming request. Neither bounds the
bytes in an outgoing request: Fluent Bit closes a chunk only near 2 MB and has
no setting to split one. JSON escaping can make a record up to six times
larger, so even a chunk well under 2 MB can exceed the gateway's 3 MiB.

throttle on the output makes a 429 pause delivery without using a retry: for at
least the Retry-After the gateway sends, which throttle.cap does not limit, or
without one for a cooldown from throttle.base to throttle.cap. Off, a 429 is an
ordinary retry.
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
      tls.verify_hostname: on
      tls.vhost: {{ $gw.host | quote }}
      throttle: on
      throttle.base: 5
      throttle.cap: 300
      retry_limit: {{ $t.retryLimit | default 60 }}
      storage.total_limit_size: {{ printf "%dM" (int ($t.bufferSizeMB | default 128)) }}
{{- end -}}
