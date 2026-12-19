{{/*
ConfigMap data payloads, kept here rather than inline in each ConfigMap so the
workloads that mount them can hash the same bytes for their checksum/config
annotation.

Hash the data alone, never the rendered object, or chart-label churn rolls
every workload on every upgrade.

Each define emits the block that sits under `data:`, already indented, and
opens with a newline; callers write `data:{{ include ... }}` with no space.
Guards on whether the object exists at all stay with the ConfigMap templates
and their consumers.
*/}}

{{- define "thoras.monitorConfigData" }}
  config.yaml: |
{{ .Values.thorasMonitor.config | indent 4 }}
{{- end }}

{{- define "thoras.timescaleConfigData" }}
  custom.conf: |
{{ .Values.metricsCollector.timescale.config.content | indent 4 }}
{{- end }}

{{- define "thoras.dashboardOauth2ProxyTemplatesData" }}
  sign_in.html: |
{{ .Files.Get "files/oauth2-proxy-sign-in.html" | indent 4 }}
{{- end }}

{{- define "thoras.dashboardOauth2ProxyConfigData" -}}
{{- $auth := .Values.thorasDashboard.auth -}}
{{- /*
Stored values from releases that predate cookieSameSite (helm upgrade
--reuse-values) lack the key, so fall back to the default here. An explicit ""
is kept: it omits the attribute.
*/ -}}
{{- $sameSite := "lax" -}}
{{- if hasKey $auth "cookieSameSite" }}{{ $sameSite = $auth.cookieSameSite | toString }}{{ end -}}
{{- if not (has $sameSite (list "lax" "strict" "none" "")) -}}
{{- fail (printf "thorasDashboard.auth.cookieSameSite must be one of lax, strict, none or \"\"; got %q" $sameSite) -}}
{{- end -}}
{{- if and (eq $sameSite "none") (not $auth.cookieSecure) -}}
{{- fail "thorasDashboard.auth.cookieSameSite none requires thorasDashboard.auth.cookieSecure: true; browsers reject SameSite=None cookies that are not Secure" -}}
{{- end -}}
  {{- if eq $auth.mode "htpasswd" }}
  oauth2-proxy.cfg: |
    # [::] binds dual-stack; Linux default bindv6only=0 also accepts IPv4 clients as ::ffff:v4.
    http_address = "[::]:{{ .Values.thorasDashboard.containerPort }}"
    upstreams = ["http://127.0.0.1:{{ include "thoras.dashboard.internalNginxPort" . }}"]
    # provider must be set; the dummy value below is unused by htpasswd auth.
    provider = "google"
    client_id = "thoras-dashboard"
    client_secret = "unused"
    email_domains = ["*"]
    htpasswd_file = "/etc/oauth2-proxy/generated/htpasswd"
    display_htpasswd_form = true
    # Do NOT set skip_provider_button=true - it bypasses the sign-in page
    # and calls the dummy provider, which 401s.
    cookie_secret_file = "/etc/oauth2-proxy/secret/cookie-secret"
    cookie_secure = {{ $auth.cookieSecure }}
    cookie_samesite = {{ $sameSite | quote }}
    reverse_proxy = true
    silence_ping_logging = true
    banner = "Sign in to the Thoras Dashboard"
    custom_templates_dir = "/etc/oauth2-proxy/templates"
  {{- else if eq $auth.mode "oidc" }}
  oauth2-proxy.cfg: |
    # [::] binds dual-stack; Linux default bindv6only=0 also accepts IPv4 clients as ::ffff:v4.
    http_address = "[::]:{{ .Values.thorasDashboard.containerPort }}"
    upstreams = ["http://127.0.0.1:{{ include "thoras.dashboard.internalNginxPort" . }}"]
    provider = {{ $auth.oidc.provider | quote }}
    oidc_issuer_url = {{ $auth.oidc.issuerURL | quote }}
    redirect_url = {{ $auth.oidc.redirectURL | quote }}
    client_secret_file = "/etc/oauth2-proxy/secret/client-secret"
    cookie_secret_file = "/etc/oauth2-proxy/secret/cookie-secret"
    email_domains = [{{ range $i, $d := $auth.oidc.emailDomains }}{{ if $i }}, {{ end }}{{ $d | quote }}{{ end }}]
    cookie_secure = {{ $auth.cookieSecure }}
    cookie_samesite = {{ $sameSite | quote }}
    reverse_proxy = true
    silence_ping_logging = true
    skip_provider_button = {{ $auth.oidc.skipProviderButton }}
    insecure_oidc_allow_unverified_email = {{ $auth.oidc.insecureAllowUnverifiedEmail }}
    banner = "Sign in to the Thoras Dashboard"
    custom_templates_dir = "/etc/oauth2-proxy/templates"
  {{- end }}
{{- end }}

{{- define "thoras.dashboardNginxConfigData" }}
  nginx.conf.template: |
    pid /tmp/nginx.pid;

    events {
      worker_connections 1024;
    }

    http {
      client_body_temp_path /tmp/client_temp;
      proxy_temp_path       /tmp/proxy_temp;
      fastcgi_temp_path     /tmp/fastcgi_temp;
      uwsgi_temp_path       /tmp/uwsgi_temp;
      scgi_temp_path        /tmp/scgi_temp;

      include       /etc/nginx/mime.types;

      # Pod-wide backstop on in-flight API calls; the api-server queues and
      # caps dashboard requests itself (X-Thoras-Client below).
      limit_conn_zone $server_name zone=thoras_dashboard_api:1m;
      limit_conn_status 503;

      # Least-privilege allowlist for dashboard -> API calls.
      # Deny by default; only routes the dashboard actually uses are allowed.
      # New dashboard API calls require a matching entry here or they will 403.
      map $request_method$request_uri $thoras_dashboard_api_allowed {
        default 0;

        # GET — reads
        ~*^GET/v1/ast(\?|$)                                                       1;
        ~*^GET/v1/ast/[^/]+/[^/]+(\?|$)                                           1;
        ~*^GET/v1/ast/[^/]+/[^/]+/actuation-events(/[^/?]+)?(\?|$)                1;
        ~*^GET/v1/ast/[^/]+/[^/]+/pods(\?|$)                                      1;
        ~*^GET/v1/ast/[^/]+/[^/]+/metrics/current(\?|$)                           1;
        ~*^GET/v1/ast/[^/]+/[^/]+/suggestions(\?|$)                               1;
        ~*^GET/v1/ast/[^/]+/[^/]+/utilization/daily(\?|$)                         1;
        ~*^GET/v1/cost-savings/settings(\?|$)                                     1;
        ~*^GET/v1/export(\?|$)                                                    1;
        ~*^GET/v1/exports/[^/?]+(\?|$)                                            1;
        ~*^GET/v1/exports/[^/?]+/download(\?|$)                                   1;
        ~*^GET/v1/instance-costs/current(\?|$)                                    1;
        ~*^GET/v1/savings-preview/export(\?|$)                                    1;
        ~*^GET/v1/system/jobs/status(\?|$)                                        1;
        ~*^GET/v1/system/namespaces(\?|$)                                         1;
        ~*^GET/v1/system/status(\?|$)                                             1;
        ~*^GET/v1/views/asts(\?|$)                                                1;
        ~*^GET/v1/views/asts/[^/]+/[^/]+(\?|$)                                    1;
        ~*^GET/v1/views/cost/analysis(\?|$)                                       1;
        ~*^GET/v1/views/cost/details(\?|$)                                        1;
        ~*^GET/v1/views/cost/details/export(\?|$)                                 1;
        ~*^GET/v1/views/cost/details/namespaces/[^/]+(\?|$)                       1;
        ~*^GET/v1/views/cost/projected(\?|$)                                      1;
        ~*^GET/v1/views/cost/savings-summary(\?|$)                                1;
        ~*^GET/v1/views/cost/savings-summary/namespaces/[^/]+(\?|$)               1;
        ~*^GET/v1/views/kpis(\?|$)                                                1;
        ~*^GET/v1/views/labels(\?|$)                                              1;
        ~*^GET/v1/views/namespaces/[^/]+/asts(\?|$)                               1;
        ~*^GET/v1/views/namespaces/[^/]+/kpis(\?|$)                               1;
        ~*^GET/v1/views/namespaces/[^/]+/labels(\?|$)                             1;
        ~*^GET/v1/views/node-pools(\?|$)                                          1;
        ~*^GET/v1/views/nodes(\?|$)                                               1;
        ~*^GET/v1/views/nodes/summary(\?|$)                                       1;
        ~*^GET/v1/pods/[^/]+/[^/]+/logs(\?|$)                                     1;
        ~*^GET/v1/persistent-volumes(\?|$)                                        1;
        ~*^GET/v1/cost/daily(\?|$)                                                1;
        ~*^GET/v1/cost/hourly(\?|$)                                               1;
        ~*^GET/v1/cost/asts(\?|$)                                                 1;
        ~*^GET/v1/cost/asts/daily(\?|$)                                           1;
        ~*^GET/v1/cost/asts/hourly(\?|$)                                          1;
        ~*^GET/v1/cost/cur/status(\?|$)                                           1;
        {{- if .Values.featureFlags.enableAutonomousReadiness }}
        ~*^GET/v1/ast/[^/]+/auto-ready(\?|$)                                      1;
        ~*^GET/v1/ast/[^/]+/signals/forecast_performance/history(\?|$)            1;
        {{- end }}
        {{- if .Values.featureFlags.enableIdleSpend }}
        ~*^GET/v1/views/cost/idle(\?|$)                                           1;
        {{- end }}
        {{- if .Values.featureFlags.enableNodeRecommendationsPreview }}
        ~*^GET/v1/node-recommendations(\?|$)                                      1;
        {{- if not .Values.thorasDashboard.read_only }}
        ~*^POST/v1/node-recommendations/[^/]+/view(\?|$)                          1;
        ~*^POST/v1/node-recommendations/[^/]+/how-to(\?|$)                        1;
        ~*^POST/v1/node-recommendations/[^/]+/defer(\?|$)                         1;
        ~*^POST/v1/node-recommendations/[^/]+/intentional(\?|$)                   1;
        ~*^POST/v1/node-recommendations/[^/]+/restore(\?|$)                       1;
        {{- end }}
        {{- end }}
        {{- if and .Values.featureFlags.enableGpuPoolsPreview (.Values.gpu | default dict).enabled }}
        ~*^GET/v1/gpu/status(\?|$)                                               1;
        ~*^GET/v1/gpu/pools(\?|$)                                                1;
        ~*^GET/v1/gpu/pools/[^/]+(\?|$)                                          1;
        ~*^GET/v1/gpu/models/[^/]+/[^/]+(\?|$)                                   1;
        {{- end }}
        {{- if .Values.featureFlags.enableCostAlerts }}
        ~*^GET/v1/cost-alerts(\?|$)                                               1;
        {{- if not .Values.thorasDashboard.read_only }}
        ~*^POST/v1/cost-alerts(\?|$)                                              1;
        ~*^PUT/v1/cost-alerts/[^/]+(\?|$)                                         1;
        ~*^DELETE/v1/cost-alerts/[^/]+(\?|$)                                      1;
        ~*^POST/v1/cost-alerts/[^/]+/test(\?|$)                                   1;
        {{- end }}
        {{- end }}
        {{- if not .Values.thorasDashboard.read_only }}


        # POST — dashboard-initiated mutations
        ~*^POST/v1/ast/candidates/[^/]+(\?|$)                                     1;
        ~*^POST/v1/ast/enroll/all(\?|$)                                           1;
        ~*^POST/v1/cost-savings/settings(\?|$)                                    1;
        {{- end }}

        # POST — reads that pass a request body (query payloads, not mutations)
        ~*^POST/v1/ast/[^/]+/metrics/series(\?|$)                                 1;

        # POST — starts a background diagnostics export; changes no cluster state
        ~*^POST/v1/exports(\?|$)                                                  1;
        {{- if not .Values.thorasDashboard.read_only }}

        # PATCH — scale mode toggle
        ~*^PATCH/v1/ast/[^/]+/[^/]+/mode(\?|$)                                    1;

        # PUT — pause/resume system-wide scaling
        ~*^PUT/v1/system/scaling(\?|$)                                            1;
        {{- end }}
      }

      server {
        {{- if .Values.thorasDashboard.auth.enabled }}
        {{- $internalPort := include "thoras.dashboard.internalNginxPort" . }}
        {{- /* No [::1] listen: oauth2-proxy only dials 127.0.0.1 and ::1 is absent on IPv4-only pods (EADDRNOTAVAIL). */}}
        # Loopback-only; oauth2-proxy sidecar fronts containerPort.
        listen       127.0.0.1:{{ $internalPort }};
        {{- else }}
        listen       {{ .Values.thorasDashboard.containerPort }};
        listen       [::]:{{ .Values.thorasDashboard.containerPort }} ipv6only=on;
        {{- end }}
        server_name  localhost;

        root   /usr/share/nginx/html;
        index  index.html index.htm;

        location /v1/ {
          if ($thoras_dashboard_api_allowed != 1) {
            return 403;
          }
          {{- $maxApi := .Values.thorasDashboard.apiMaxConcurrentRequests | int }}
          {{- if or (lt $maxApi 0) (gt $maxApi 65535) }}
          {{- fail "thorasDashboard.apiMaxConcurrentRequests must be 0 (no cap) or 1-65535" }}
          {{- end }}
          {{- if gt $maxApi 0 }}
          limit_conn thoras_dashboard_api {{ $maxApi }};
          error_page 503 @dashboard_api_busy;
          {{- end }}
          proxy_pass http://thoras-api-server-v2;
          # Overwrites any client value so the api-server's dashboard limit always applies.
          proxy_set_header X-Thoras-Client dashboard;
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          {{- if eq (include "thoras.apiClientEnabled" .) "true" }}
          proxy_set_header Authorization "Bearer ${SIMPLE_AUTH_SECRET}";
          {{- end }}
          {{- if .Values.thorasDashboard.auth.enabled }}
          # Identity headers oauth2-proxy sets after authenticating the
          # session; the api-server records them for audit attribution.
          # Depends on auth.extraArgs not disabling pass_user_headers or
          # skip_auth_strip_headers.
          proxy_set_header X-Forwarded-Email $http_x_forwarded_email;
          proxy_set_header X-Forwarded-User $http_x_forwarded_user;
          {{- else }}
          # No sidecar in front to authenticate these, so strip whatever
          # a client sent.
          proxy_set_header X-Forwarded-Email "";
          proxy_set_header X-Forwarded-User "";
          {{- end }}
        }

        # Only nginx's own limit_conn 503s land here; proxied responses pass through.
        location @dashboard_api_busy {
          default_type application/json;
          add_header Retry-After 1 always;
          return 503 '{"status":503,"title":"Service Unavailable","detail":"too many concurrent dashboard requests, retry shortly"}';
        }

        location /config.json {
            default_type application/json;
            {{- /* A copy: values must not change between the renders that include this. */}}
            {{- $extras := deepCopy (.Values.thorasDashboard.extras | default dict) -}}
            {{- $_ := include "thoras.aliasBilledCostExtra" $extras -}}
            {{- $enableUpdateScaleModeApi := .Values.featureFlags.enableUpdateScaleModeApi -}}
            {{- $enableGpuPoolsPreview := and .Values.featureFlags.enableGpuPoolsPreview (.Values.gpu | default dict).enabled | default false -}}
            {{- if .Values.thorasDashboard.read_only -}}
              {{- $_ := set $extras "disable_onboarding" true -}}
              {{- $_ := set $extras "enable_scaling_pause" false -}}
              {{- $_ := set $extras "cost_alerts_edit" false -}}
              {{- $_ := set $extras "node_recommendations_edit" false -}}
              {{- $enableUpdateScaleModeApi = false -}}
            {{- end }}
            return 200 '{ "api_base_url": "", "version": "{{ .Chart.Version }}", "platformVersion": "{{ .Values.thorasVersion }}", "featureFlags": {"ignoreNewPods": {{ .Values.thorasForecast.ignoreNewPods }}, "enableUpdateScaleModeApi": {{ $enableUpdateScaleModeApi }}, "enablePodLogStreaming": {{ .Values.featureFlags.enablePodLogStreaming | default false }}, "enableAutonomousReadiness": {{ .Values.featureFlags.enableAutonomousReadiness | default false }}, "enableIdleSpend": {{ .Values.featureFlags.enableIdleSpend | default false }}, "enableCostAlerts": {{ .Values.featureFlags.enableCostAlerts | default false }}, "enableNodeRecommendationsPreview": {{ .Values.featureFlags.enableNodeRecommendationsPreview | default false }}, "enableGpuPoolsPreview": {{ $enableGpuPoolsPreview }}}, "extra": {{ toJson $extras }} }';
        }

        location / {
          try_files $uri /index.html;
        }

        location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2|ttf|eot|otf|ttf|map)$ {
          expires 1y;
          access_log off;
          add_header Cache-Control "public";
        }

        error_page   500 502 503 504  /50x.html;
        location = /50x.html {
          root   /usr/share/nginx/html;
        }
      }
    }
{{- end }}
