{{/*
GPU collector objects shared by the thoras chart (behind gpu.enabled) and the
thoras-gpu-collector chart. Each object template takes

  (dict "root" $ "c" $config)

where $config is a dict that names the objects and says which parts to render:

  helpers             prefix of the calling chart's helpers, such as "thoras"
  workerName          GPU worker Deployment, ServiceAccount, Service, pod label
  clusterRoleName     its ClusterRole and ClusterRoleBinding
  workerPolicyName    its NetworkPolicy
  databaseName        GPU database Deployment, ServiceAccount, Service, pod label
  databaseDbName      database the worker connects to
  databasePolicyName  the GPU database's NetworkPolicy
  databaseClients     pod `app` labels admitted to the GPU database
  databaseClientsComment  the comment on that NetworkPolicy rule
  registrySecretName  pull secret for both ServiceAccounts without imageCredentials.secretRef
  monitorConfig       mount the thoras chart's monitor and system ConfigMaps
  export              serve the GPU-only diagnostics export from the worker
  exportAuthSecret    when set, a secretRef name for the export's shared secret

Values are read from the calling chart's root at the thoras chart's paths
(gpu, thorasWorker, metricsCollector.timescale, imageCredentials, ...), so a
gpu block carries over between the two charts.

The calling chart defines these helpers under its prefix, with the thoras
chart's arguments and output: resourceLabels, componentLabels, podAnnotations,
globalEnv, topologySpreadConstraints, networkPolicyFlavor, apiServerEgressRule,
imageTag, secretRef, timescaleTlsEnabled, timescaleTlsServerDir,
timescaleDsnParams, timescaleCaVolume, timescaleCaVolumeMount, telemetryEnv,
fipsGoEnv, and monitorConfigData when monitorConfig is set.
*/}}

{{/*
Port of gpu.prometheus.url, for the GPU worker's NetworkPolicy egress: the
explicit port, else 443 for https and 80 for http. Empty when the URL is empty.
Fails on a URL that is not http(s) with a host.
*/}}
{{- define "thoras-gpu.prometheusPort" -}}
{{- $url := dig "prometheus" "url" "" (.Values.gpu | default dict) -}}
{{- if $url -}}
{{- $u := urlParse $url -}}
{{- if not (and (has $u.scheme (list "http" "https")) $u.host) -}}
{{- fail (printf "gpu.prometheus.url must be an http:// or https:// URL with a host, such as http://prometheus-server.monitoring.svc:9090; got %q" $url) -}}
{{- end -}}
{{- $port := regexFind "[0-9]+$" (regexFind ":[0-9]+$" $u.host) -}}
{{- if $port -}}{{ $port }}{{- else if eq $u.scheme "https" -}}443{{- else -}}80{{- end -}}
{{- end -}}
{{- end }}

{{/*
Size of the GPU database PVC. gpu.database.persistence.size when set, else
gpu.maxStorageMB plus 50% headroom, rounded up to whole Gi. Fails on a size
below gpu.maxStorageMB plus 25%, which leaves no room for WAL and compression
work once the tables reach the cap, and on gpu.maxStorageMB 0, which leaves
the disk with no cap at all. Nil-safe for --reuse-values.
*/}}
{{- define "thoras-gpu.databasePvcSize" -}}
{{- $gpu := .Values.gpu | default dict -}}
{{- $maxMB := dig "maxStorageMB" 2048 $gpu | int -}}
{{- if le $maxMB 0 -}}
{{- fail (printf "gpu.maxStorageMB must be above 0 when gpu.enabled is true: the GPU database's disk fills with no cap. Got %d" $maxMB) -}}
{{- end -}}
{{- $size := dig "database" "persistence" "size" "" $gpu | toString -}}
{{- if $size -}}
{{- $m := regexFindAll "^[1-9][0-9]*(Mi|Gi|Ti)$" $size -1 -}}
{{- if not $m -}}
{{- fail (printf "gpu.database.persistence.size must be a whole number of Mi, Gi or Ti, such as 5Gi; got %q" $size) -}}
{{- end -}}
{{- $n := regexFind "^[0-9]+" $size | int -}}
{{- $unit := regexFind "(Mi|Gi|Ti)$" $size -}}
{{- $mi := $n -}}
{{- if eq $unit "Gi" -}}{{- $mi = mul $n 1024 -}}{{- else if eq $unit "Ti" -}}{{- $mi = mul $n 1048576 -}}{{- end -}}
{{- if lt (mul $mi 4) (mul $maxMB 5) -}}
{{- fail (printf "gpu.database.persistence.size %s is below gpu.maxStorageMB (%d) plus 25%%: raise it to at least %dMi, lower gpu.maxStorageMB, or leave the size empty to derive it" $size $maxMB (div (add (mul $maxMB 5) 3) 4)) -}}
{{- end -}}
{{- $size -}}
{{- else -}}
{{- printf "%dGi" (div (add (mul $maxMB 3) 2047) 2048) -}}
{{- end -}}
{{- end -}}
