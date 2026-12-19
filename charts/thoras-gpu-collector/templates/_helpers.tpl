{{/* The thoras-gpu library's helpers for this chart; see its _helpers.tpl. */}}

{{/* Names and parts of the GPU collector objects. */}}
{{- define "thoras-gpu-collector.gpuLibConfig" -}}
helpers: thoras-gpu-collector
workerName: thoras-gpu-collector-worker
{{- /* Cluster-scoped, so named after the namespace: no clash with a thoras release or another install. */}}
clusterRoleName: thoras-gpu-collector-{{ .Release.Namespace }}
workerPolicyName: thoras-gpu-collector-worker
databaseName: thoras-gpu-collector-database
databaseDbName: gpu
databasePolicyName: thoras-gpu-collector-database
databaseClients:
  - thoras-gpu-collector-worker
databaseClientsComment: Only the GPU worker reaches the GPU database
registrySecretName: {{ include "thoras-gpu-collector.registrySecretName" . }}
monitorConfig: false
export: {{ dig "export" "enabled" true (.Values.gpu | default dict) }}
{{- if dig "export" "authSecret" true (.Values.gpu | default dict) }}
exportAuthSecret: gpu-export-auth-secret
{{- end }}
{{- end -}}

{{- define "thoras-gpu-collector.registrySecretName" -}}thoras-gpu-collector-registry{{- end -}}

{{/* Secret holding the GPU database and export credentials. */}}
{{- define "thoras-gpu-collector.secretName" -}}
{{- .Values.existingSecret | default "thoras-gpu-collector" -}}
{{- end -}}

{{/*
Secret+key a consumer reads a credential from. Every credential is a key of
the same name in the chart's Secret or existingSecret.
*/}}
{{- define "thoras-gpu-collector.secretRef" -}}
name: {{ include "thoras-gpu-collector.secretName" .root }}
key: {{ .name }}
{{- end -}}

{{- define "thoras-gpu-collector.componentLabels" -}}
app.kubernetes.io/name: {{ .root.Chart.Name }}
{{- with .root.Values.labels }}
{{ toYaml . }}
{{- end -}}
{{- end -}}

{{- define "thoras-gpu-collector.resourceLabels" -}}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version | replace "+" "_" }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{ include "thoras-gpu-collector.componentLabels" . }}
{{- end -}}

{{/* Chart defaults, overridden by podAnnotations on the same key. */}}
{{- define "thoras-gpu-collector.podAnnotations" -}}
{{- $merged := mergeOverwrite (deepCopy (.defaults | default dict)) (deepCopy (.root.Values.podAnnotations | default dict)) }}
{{- if $merged }}
{{- toYaml $merged }}
{{- end }}
{{- end }}

{{- define "thoras-gpu-collector.topologySpreadConstraints" -}}
{{- with .root.Values.topologySpreadConstraints -}}
topologySpreadConstraints:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{- define "thoras-gpu-collector.globalEnv" -}}
{{- $out := list -}}
{{- with .Values.proxy.httpProxy -}}
{{- $out = append $out (dict "name" "HTTP_PROXY" "value" .) -}}
{{- $out = append $out (dict "name" "http_proxy" "value" .) -}}
{{- end -}}
{{- with .Values.proxy.httpsProxy -}}
{{- $out = append $out (dict "name" "HTTPS_PROXY" "value" .) -}}
{{- $out = append $out (dict "name" "https_proxy" "value" .) -}}
{{- end -}}
{{- with .Values.proxy.noProxy -}}
{{- $out = append $out (dict "name" "NO_PROXY" "value" .) -}}
{{- $out = append $out (dict "name" "no_proxy" "value" .) -}}
{{- end -}}
{{- range .Values.env -}}
{{- $out = append $out . -}}
{{- end -}}
{{- if $out -}}
{{ toYaml $out -}}
{{- end -}}
{{- end }}

{{- define "thoras-gpu-collector.networkPolicyFlavor" -}}
{{- $flavor := .Values.networkPolicy.flavor -}}
{{- if not (or (eq $flavor "kubernetes") (eq $flavor "cilium")) -}}
{{- fail (printf "networkPolicy.flavor must be either \"kubernetes\" or \"cilium\", got %q" $flavor) -}}
{{- end -}}
{{- $flavor -}}
{{- end -}}

{{/* Emits nothing when the port list is empty, rather than allowing egress on every port. */}}
{{- define "thoras-gpu-collector.apiServerEgressRule" -}}
{{- with .Values.networkPolicy.apiServerPorts -}}
- ports:
  {{- range . }}
  - port: {{ . }}
    protocol: TCP
  {{- end }}
{{- end -}}
{{- end -}}

{{- define "thoras-gpu-collector.imageTag" -}}
{{- default .root.Values.thorasVersion .tag -}}
{{- end -}}

{{- /* The GPU database runs without TLS, the GPU worker sends no telemetry and there is no FIPS mode. */}}
{{- define "thoras-gpu-collector.timescaleTlsEnabled" -}}{{- end -}}
{{- define "thoras-gpu-collector.timescaleTlsServerDir" -}}/etc/thoras/timescale-tls{{- end -}}
{{- define "thoras-gpu-collector.timescaleDsnParams" -}}{{- end -}}
{{- define "thoras-gpu-collector.timescaleCaVolume" -}}{{- end -}}
{{- define "thoras-gpu-collector.timescaleCaVolumeMount" -}}{{- end -}}
{{- define "thoras-gpu-collector.telemetryEnv" -}}{{- end -}}
{{- define "thoras-gpu-collector.fipsGoEnv" -}}{{- end -}}
