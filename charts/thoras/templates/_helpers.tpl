{{- define "imagePullSecret" }}
{{- printf "{\"auths\": {\"%s\": {\"auth\": \"%s\"}}}" .Values.imageCredentials.registry (printf "%s:%s" .Values.imageCredentials.username .Values.imageCredentials.password | b64enc) | b64enc }}
{{- end }}

{{/*
Component labels - merges global + component labels (no Helm labels)
Usage: include "thoras.componentLabels" (dict "root" . "component" .Values.thorasWorker.labels)
*/}}
{{- define "thoras.componentLabels" -}}
app.kubernetes.io/name: {{ .root.Chart.Name }}
{{- $globalLabels := .root.Values.labels | default dict }}
{{- $componentLabels := .component | default dict }}
{{- $merged := mustMerge (deepCopy $componentLabels) $globalLabels }}
{{- if $merged -}}
{{- toYaml $merged | nindent 0 -}}
{{- end -}}
{{- end -}}

{{/*
Resource labels - includes Helm labels + component labels (for Deployment/Service/etc metadata)
Usage: include "thoras.resourceLabels" (dict "root" . "component" .Values.thorasWorker.labels)
*/}}
{{- define "thoras.resourceLabels" -}}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version | replace "+" "_" }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- $componentLabels := include "thoras.componentLabels" . | trim }}
{{- if $componentLabels }}
{{ $componentLabels }}
{{- end }}
{{- end -}}

{{/*
Pod annotations - merges chart defaults, global podAnnotations and component-specific podAnnotations.
Later sources win on the same key: component over global over defaults, so users can override a chart default.
Usage: include "thoras.podAnnotations" (dict "root" . "component" .Values.thorasWorker.podAnnotations)
Optional: "defaults" (dict) - annotations the chart sets unless the user sets the same key.
*/}}
{{- define "thoras.podAnnotations" -}}
{{- $merged := mergeOverwrite (deepCopy (.defaults | default dict)) (deepCopy (.root.Values.podAnnotations | default dict)) (.component | default dict) }}
{{- if $merged }}
{{- toYaml $merged }}
{{- end }}
{{- end }}

{{/*
Default affinity for metricsCollector - anti-affinity with forecast-worker
*/}}
{{- define "thoras.metricsCollector.defaultAffinity" -}}
{{- if .Values.featureFlags.enableForecastCollectorAntiAffinity }}
podAntiAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
  - weight: 100
    podAffinityTerm:
      labelSelector:
        matchExpressions:
        - key: app
          operator: In
          values:
          - thoras-forecast-worker
      topologyKey: kubernetes.io/hostname
{{- end }}
{{- end }}

{{/*
Truthy when the operator runs in the node's network namespace. Nil-safe for
stored values that predate thorasOperator.hostNetwork.
*/}}
{{- define "thoras.operatorHostNetwork" -}}
{{- if (dig "hostNetwork" "enabled" false (.Values.thorasOperator | default dict)) }}true{{- end }}
{{- end }}

{{/*
Default affinity for thorasOperator - soft anti-affinity with self to spread replicas across nodes
*/}}
{{- define "thoras.thorasOperator.defaultAffinity" -}}
podAntiAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
  - weight: 100
    podAffinityTerm:
      labelSelector:
        matchExpressions:
        - key: app
          operator: In
          values:
          - thoras-operator
      topologyKey: kubernetes.io/hostname
{{- end }}

{{/*
Default affinity for thorasForecast - anti-affinity with metrics-collector and self
*/}}
{{- define "thoras.thorasForecast.defaultAffinity" -}}
{{- if or .Values.featureFlags.enableForecastCollectorAntiAffinity .Values.thorasForecast.enableSelfAntiAffinity }}
podAntiAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
  {{- if .Values.featureFlags.enableForecastCollectorAntiAffinity }}
  - weight: 100
    podAffinityTerm:
      labelSelector:
        matchExpressions:
        - key: app
          operator: In
          values:
          - metrics-collector
      topologyKey: kubernetes.io/hostname
  {{- end }}
  {{- if .Values.thorasForecast.enableSelfAntiAffinity }}
  - weight: 95
    podAffinityTerm:
      labelSelector:
        matchExpressions:
        - key: app
          operator: In
          values:
          - thoras-forecast-worker
      topologyKey: kubernetes.io/hostname
  {{- end }}
{{- end }}
{{- end }}

{{/*
ClusterRole + ClusterRoleBinding for read-only access to cluster-scoped
resources (nodes, PVs, storageclasses, Karpenter NodePools and NodeClaims) — a
namespaced Role can never grant these.
Usage: include "thoras.clusterScopedReadRbac" (dict "root" . "name" "thoras-operator-cluster-scoped"
         "labels" .Values.thorasOperator.labels "serviceAccountName" .Values.thorasOperator.serviceAccount.name)
*/}}
{{- define "thoras.clusterScopedReadRbac" -}}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: {{ .name }}
  namespace: {{ .root.Release.Namespace }}
  labels:
    {{- include "thoras.resourceLabels" (dict "root" .root "component" .labels) | nindent 4 }}
rules:
- apiGroups:
  - ""
  resources:
  - nodes
  - persistentvolumes
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - storage.k8s.io
  resources:
  - storageclasses
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - karpenter.sh
  resources:
  - nodepools
  - nodeclaims
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - metrics.k8s.io
  resources:
  - nodes
  verbs:
  - list
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  labels:
    {{- include "thoras.resourceLabels" (dict "root" .root "component" .labels) | nindent 4 }}
  name: {{ .name }}
  namespace: {{ .root.Release.Namespace }}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: {{ .name }}
subjects:
- kind: ServiceAccount
  name: {{ .serviceAccountName }}
  namespace: {{ .root.Release.Namespace }}
{{- end -}}

{{/*
Returns "true" when rbac.namespaces scopes workload access and does not list
the release namespace, so a component's namespaced read rules leave out its
own namespace.
Usage: {{ if include "thoras.releaseNamespaceUnlisted" . }}
*/}}
{{- define "thoras.releaseNamespaceUnlisted" -}}
{{- if and .Values.rbac.namespaces (not (has .Release.Namespace .Values.rbac.namespaces)) -}}
true
{{- end -}}
{{- end -}}

{{/*
Explicit get/list/watch rules for the resources Thoras discovers and sizes,
in place of a blanket `apiGroups: ['*'] resources: ['*']` rule that would
also grant read access to Secrets. Shared by the api-server, operator, and
worker ClusterRoles/Roles.
Usage: {{ include "thoras.workloadReadRules" . }}
*/}}
{{- define "thoras.workloadReadRules" -}}
- apiGroups:
  - ""
  resources:
  - pods
  - nodes
  - namespaces
  - services
  - events
  - persistentvolumes
  - persistentvolumeclaims
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - apps
  resources:
  - deployments
  - statefulsets
  - daemonsets
  - replicasets
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - batch
  resources:
  - jobs
  - cronjobs
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - autoscaling
  resources:
  - horizontalpodautoscalers
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - autoscaling.k8s.io
  resources:
  - verticalpodautoscalers
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - policy
  resources:
  - poddisruptionbudgets
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - argoproj.io
  resources:
  - rollouts
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - metrics.k8s.io
  resources:
  - pods
  - nodes
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - external.metrics.k8s.io
  resources:
  - '*'
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - storage.k8s.io
  resources:
  - storageclasses
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - thoras.ai
  resources:
  - '*'
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - coordination.k8s.io
  resources:
  - leases
  verbs:
  - get
  - list
  - watch
{{- end -}}

{{/*
Global environment variables (proxy settings + user-defined env) injected into all containers.
*/}}
{{/*
Returns a YAML list of global env var entries (proxy + user-defined), or empty string.
Indent the output at the call site: {{- include "thoras.globalEnv" . | indent 10 }}
*/}}
{{/*
True when the chart should use an external TimescaleDB instead of deploying one.
*/}}
{{- define "thoras.externalTimescaleEnabled" -}}
{{- if or .Values.externalTimescale.dsn .Values.externalTimescale.secretRefName -}}
true
{{- end -}}
{{- end -}}

{{/*
Cloud sync can take its cluster key from values or obtain one by joining the
console, never both. These three decide which, and every consumer asks them
rather than re-reading the values.

A half-set secretRef reads as unconfigured here, matching how the chart has
always treated one: the value is silently omitted rather than guarded. NOTES.txt
warns about it, since with auto-join that silence would switch the install into
a different mode.
*/}}
{{- define "thoras.cloudSyncPinned" -}}
{{- if or .Values.cloudSync.clusterKey (and .Values.cloudSync.clusterKeySecretRefName .Values.cloudSync.clusterKeySecretRefKey) -}}
true
{{- end -}}
{{- end -}}

{{- define "thoras.cloudSyncJoinConfigured" -}}
{{- if or .Values.cloudSync.joinSecret (and .Values.cloudSync.joinSecretSecretRefName .Values.cloudSync.joinSecretSecretRefKey) -}}
true
{{- end -}}
{{- end -}}

{{/*
Auto-join runs only when a join secret is configured, no key is pinned, and the
controller is present to make the call.

thorasConfigController.enableClusterAutoJoin can only force it *off*: there is
nothing to present without a secret, so an explicit `true` would otherwise emit
an exchange plan carrying an empty one and crash-loop the controller.
*/}}
{{- define "thoras.clusterAutoJoinActive" -}}
{{- if eq (.Values.thorasConfigController.enableClusterAutoJoin | toString) "false" -}}
{{- else if and (eq (include "thoras.cloudSyncJoinConfigured" .) "true") (ne (include "thoras.cloudSyncPinned" .) "true") .Values.thorasConfigController.enabled -}}
true
{{- end -}}
{{- end -}}

{{/*
thorasDashboard.ingressSources as JSON, validated. A misspelled key could render
a rule that matches more sources than intended, so keys are checked per flavor.
*/}}
{{- define "thoras.dashboard.ingressSources" -}}
{{- $sources := .Values.thorasDashboard.ingressSources | default list -}}
{{- if and $sources .Values.thorasDashboard.enabled -}}
{{- if not .Values.networkPolicy.enabled -}}
{{- fail "thorasDashboard.ingressSources requires networkPolicy.enabled: true" -}}
{{- end -}}
{{- $flavor := include "thoras.networkPolicyFlavor" . -}}
{{- range $sources -}}
{{- if not (and (kindIs "map" .) .) -}}
{{- fail (printf "thorasDashboard.ingressSources entries must be non-empty maps, got %v" .) -}}
{{- end -}}
{{- range $key, $_ := . -}}
{{- if eq $flavor "cilium" -}}
{{- if not (hasPrefix "from" $key) -}}
{{- fail (printf "thorasDashboard.ingressSources: %q is not valid with networkPolicy.flavor cilium; use from-fields such as fromEndpoints, fromCIDR or fromEntities" $key) -}}
{{- end -}}
{{- else if not (has $key (list "namespaceSelector" "podSelector" "ipBlock")) -}}
{{- fail (printf "thorasDashboard.ingressSources: %q is not valid with networkPolicy.flavor kubernetes; use namespaceSelector, podSelector or ipBlock" $key) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $sources -}}
{{- end -}}

{{/*
The supported way to read networkPolicy.flavor. Every network-policy template
branches on the result, so an unknown value fails the render here rather than
falling through every branch and emitting no policy at all.
*/}}
{{- define "thoras.networkPolicyFlavor" -}}
{{- $flavor := .Values.networkPolicy.flavor -}}
{{- if not (or (eq $flavor "kubernetes") (eq $flavor "cilium")) -}}
{{- fail (printf "networkPolicy.flavor must be either \"kubernetes\" or \"cilium\", got %q" $flavor) -}}
{{- end -}}
{{- $flavor -}}
{{- end -}}

{{/*
"true" when the worker syncs to the console.
*/}}
{{- define "thoras.cloudSyncActive" -}}
{{- if and .Values.cloudSync.baseUrl (or (and .Values.cloudSync.clusterKeyID (ne (include "thoras.cloudSyncJoinConfigured" .) "true")) (eq (include "thoras.clusterAutoJoinActive" .) "true")) -}}
true
{{- end -}}
{{- end -}}

{{/*
Egress rule allowing components to reach the Kubernetes API server, for the
"kubernetes" NetworkPolicy flavor.

Standard NetworkPolicy cannot target the API server by label, so this permits
egress to any destination on the configured ports. Policy is enforced after
kube-proxy DNATs the service address to the real endpoint, so the ports must
match what the API server actually listens on rather than the service port.
Use the cilium flavor for precise scoping.

Emits nothing when the port list is empty, leaving the rule out entirely
instead of rendering a rule that would allow egress on every port.
*/}}
{{- define "thoras.apiServerEgressRule" -}}
{{- with .Values.networkPolicy.apiServerPorts -}}
- ports:
  {{- range . }}
  - port: {{ . }}
    protocol: TCP
  {{- end }}
{{- end -}}
{{- end -}}

{{/*
True when the metrics collector should use a persistent volume.
Tri-state: an explicit metricsCollector.persistence.enabled (true/false) is
always honored. When it is unset, infer "on" if the customer configured any
persistence knob (storageClassName, pvcStorageRequestSize, or a fileSystemId).
This avoids the silent footgun where knobs are set but enabled is forgotten.
*/}}
{{- define "thoras.persistenceEnabled" -}}
{{- $p := .Values.metricsCollector.persistence -}}
{{- if not (kindIs "invalid" $p.enabled) -}}
{{- if $p.enabled -}}true{{- end -}}
{{- else if or $p.storageClassName $p.pvcStorageRequestSize $p.createEFSStorageClass.fileSystemId -}}
true
{{- end -}}
{{- end -}}

{{- define "thoras.globalEnv" -}}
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

{{/*
Resolution for every chart-managed credential, one entry per logical value:

  mode: existing  read from a Secret the customer manages
        values    pinned in values, stored in `thoras-helm-values`
        seed      generated by config-controller into `thoras-config-controller`

`secret`/`key` say where consumers read the value in every mode. `value` is
the plaintext, present only for mode=values. `generate`/`migrateFrom` are the
config-controller seeding spec, present only for mode=seed. Values whose
feature is off are omitted entirely.

Sole source of truth for the ref helpers, `thoras-helm-values`, the
controller's projected volume, and its config file. Resolve here, nowhere
else.

Generation lengths must stay equal to what the chart used to produce so that
migrated and generated values are indistinguishable.
*/}}
{{- define "thoras.secretPlan" -}}
{{- $auth := .Values.thorasDashboard.auth -}}
{{- $htpasswdMode := and .Values.thorasDashboard.enabled $auth.enabled (eq $auth.mode "htpasswd") -}}
{{- $oidcMode := and .Values.thorasDashboard.enabled $auth.enabled (eq $auth.mode "oidc") -}}
{{- $timescale := .Values.metricsCollector.timescale -}}
{{- $external := include "thoras.externalTimescaleEnabled" . -}}
{{- $plan := list -}}

{{- $ac := .Values.apiClientSecret -}}
{{- if eq (include "thoras.apiClientEnabled" .) "true" -}}
{{- if $ac.existingSecret.secretName -}}
{{- $plan = append $plan (dict "name" "api-client-secret" "mode" "existing" "secret" $ac.existingSecret.secretName "key" $ac.existingSecret.secretKey) -}}
{{- else if $ac.secret -}}
{{- $plan = append $plan (dict "name" "api-client-secret" "mode" "values" "secret" "thoras-helm-values" "key" "api-client-secret" "value" $ac.secret) -}}
{{- else -}}
{{- /* With no legacy Secret left to adopt, config-controller seeds a fresh value. */ -}}
{{- $mf := list -}}
{{- if include "thoras.legacySecretRendered" (dict "root" . "secret" "api-client-secret" "managedKey" "api-client-secret") -}}
{{- $mf = append $mf (dict "secret" "api-client-secret" "key" "secret") -}}
{{- end -}}
{{- $entry := dict "name" "api-client-secret" "mode" "seed" "secret" "thoras-config-controller" "key" "api-client-secret" "generate" (dict "type" "alphanumeric" "length" 32) -}}
{{- if $mf -}}{{- $_ := set $entry "migrateFrom" $mf -}}{{- end -}}
{{- $plan = append $plan $entry -}}
{{- end -}}
{{- end -}}

{{- if $htpasswdMode -}}
{{- $existing := $auth.htpasswd.existingSecret -}}
{{- if $existing.secretName -}}
{{- $plan = append $plan (dict "name" "dashboard-auth-password" "mode" "existing" "secret" $existing.secretName "key" $existing.passwordKey) -}}
{{- $plan = append $plan (dict "name" "dashboard-auth-cookie-secret" "mode" "existing" "secret" $existing.secretName "key" $existing.cookieSecretKey) -}}
{{- else -}}
{{- if $auth.htpasswd.password -}}
{{- $plan = append $plan (dict "name" "dashboard-auth-password" "mode" "values" "secret" "thoras-helm-values" "key" "dashboard-auth-password" "value" $auth.htpasswd.password) -}}
{{- else -}}
{{- $plan = append $plan (dict "name" "dashboard-auth-password" "mode" "seed" "secret" "thoras-config-controller" "key" "dashboard-auth-password" "generate" (dict "type" "alphanumeric" "length" 24)) -}}
{{- end -}}
{{- if $auth.htpasswd.cookieSecret -}}
{{- $plan = append $plan (dict "name" "dashboard-auth-cookie-secret" "mode" "values" "secret" "thoras-helm-values" "key" "dashboard-auth-cookie-secret" "value" $auth.htpasswd.cookieSecret) -}}
{{- else -}}
{{- $plan = append $plan (dict "name" "dashboard-auth-cookie-secret" "mode" "seed" "secret" "thoras-config-controller" "key" "dashboard-auth-cookie-secret" "generate" (dict "type" "alphanumeric" "length" 32) "validate" (dict "byteLengths" (list 16 24 32))) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- if $oidcMode -}}
{{- $existing := $auth.oidc.existingSecret -}}
{{- $plan = append $plan (dict "name" "dashboard-oidc-client-id" "mode" "existing" "secret" $existing.secretName "key" $existing.clientIDKey) -}}
{{- $plan = append $plan (dict "name" "dashboard-oidc-client-secret" "mode" "existing" "secret" $existing.secretName "key" $existing.clientSecretKey) -}}
{{- $plan = append $plan (dict "name" "dashboard-oidc-cookie-secret" "mode" "existing" "secret" $existing.secretName "key" $existing.cookieSecretKey) -}}
{{- end -}}

{{- /* DSN and password are coupled: bundled seeds both, external has no
       password at all. The seeded DSN embeds the seeded password; while the
       legacy Secret is a migration source, config-controller cross-checks the
       pair as it migrates both. */ -}}
{{- if $external -}}
{{- if .Values.externalTimescale.secretRefName -}}
{{- $plan = append $plan (dict "name" "timescale-dsn" "mode" "existing" "secret" .Values.externalTimescale.secretRefName "key" .Values.externalTimescale.secretRefKey) -}}
{{- else -}}
{{- $plan = append $plan (dict "name" "timescale-dsn" "mode" "values" "secret" "thoras-helm-values" "key" "timescale-dsn" "value" .Values.externalTimescale.dsn) -}}
{{- end -}}
{{- else -}}
{{- $tsPwMf := list -}}
{{- $tsDsnMf := list -}}
{{- if include "thoras.legacySecretRendered" (dict "root" . "secret" "thoras-timescale-password" "managedKey" "timescale-password") -}}
{{- $tsPwMf = append $tsPwMf (dict "secret" "thoras-timescale-password" "key" "password") -}}
{{- $tsDsnMf = append $tsDsnMf (dict "secret" "thoras-timescale-password" "key" "host") -}}
{{- end -}}
{{- $tsPw := dict "name" "timescale-password" "mode" "seed" "secret" "thoras-config-controller" "key" "timescale-password" "generate" (dict "type" "alphanumeric" "length" 16) -}}
{{- if $tsPwMf -}}{{- $_ := set $tsPw "migrateFrom" $tsPwMf -}}{{- end -}}
{{- $plan = append $plan $tsPw -}}
{{- $format := printf "postgres://postgres:%%s@%s:%d" $timescale.name ($timescale.containerPort | int) -}}
{{- $tsDsn := dict "name" "timescale-dsn" "mode" "seed" "secret" "thoras-config-controller" "key" "timescale-dsn" "generate" (dict "type" "format" "format" $format "args" (list "timescale-password")) -}}
{{- if $tsDsnMf -}}{{- $_ := set $tsDsn "migrateFrom" $tsDsnMf -}}{{- end -}}
{{- $plan = append $plan $tsDsn -}}
{{- end -}}

{{- /* The GPU database is always bundled, so its pair is always seeded. gpu
       may be missing entirely after `helm upgrade --reuse-values`. */ -}}
{{- if (.Values.gpu | default dict).enabled -}}
{{- $plan = append $plan (dict "name" "gpu-timescale-password" "mode" "seed" "secret" "thoras-config-controller" "key" "gpu-timescale-password" "generate" (dict "type" "alphanumeric" "length" 32)) -}}
{{- $format := printf "postgres://postgres:%%s@%s:%d" (include "thoras.gpuDatabaseName" .) ($timescale.containerPort | int) -}}
{{- $plan = append $plan (dict "name" "gpu-timescale-dsn" "mode" "seed" "secret" "thoras-config-controller" "key" "gpu-timescale-dsn" "generate" (dict "type" "format" "format" $format "args" (list "gpu-timescale-password"))) -}}
{{- end -}}

{{- /* Slack and cloud-sync are never seeded; unset means the consuming env
       var is omitted entirely. */ -}}
{{- if and .Values.slackWebhookUrlSecretRefName .Values.slackWebhookUrlSecretRefKey -}}
{{- $plan = append $plan (dict "name" "slack-webhook-url" "mode" "existing" "secret" .Values.slackWebhookUrlSecretRefName "key" .Values.slackWebhookUrlSecretRefKey) -}}
{{- else if .Values.slackWebhookUrl -}}
{{- $plan = append $plan (dict "name" "slack-webhook-url" "mode" "values" "secret" "thoras-helm-values" "key" "slack-webhook-url" "value" .Values.slackWebhookUrl) -}}
{{- end -}}

{{- /* A pinned key and a join secret are mutually exclusive: the cluster key is
       one plan entry, so it is either read from values or obtained from the
       console, never both. Pinned wins and cloud sync is disabled, rather than
       failing an upgrade that merely added a join secret; NOTES.txt says so. */ -}}
{{- $pinnedKey := include "thoras.cloudSyncPinned" . -}}
{{- if eq $pinnedKey "true" -}}
{{- if and .Values.cloudSync.clusterKeySecretRefName .Values.cloudSync.clusterKeySecretRefKey -}}
{{- $plan = append $plan (dict "name" "cloud-sync-cluster-key" "mode" "existing" "secret" .Values.cloudSync.clusterKeySecretRefName "key" .Values.cloudSync.clusterKeySecretRefKey) -}}
{{- else -}}
{{- $plan = append $plan (dict "name" "cloud-sync-cluster-key" "mode" "values" "secret" "thoras-helm-values" "key" "cloud-sync-cluster-key" "value" .Values.cloudSync.clusterKey) -}}
{{- end -}}
{{- else if eq (include "thoras.clusterAutoJoinActive" .) "true" -}}
{{- if and .Values.cloudSync.joinSecretSecretRefName .Values.cloudSync.joinSecretSecretRefKey -}}
{{- $plan = append $plan (dict "name" "cloud-sync-join-secret" "mode" "existing" "secret" .Values.cloudSync.joinSecretSecretRefName "key" .Values.cloudSync.joinSecretSecretRefKey) -}}
{{- else -}}
{{- $plan = append $plan (dict "name" "cloud-sync-join-secret" "mode" "values" "secret" "thoras-helm-values" "key" "cloud-sync-join-secret" "value" .Values.cloudSync.joinSecret) -}}
{{- end -}}
{{- /* Seeded once and never rotated: it is what makes a re-join resolve the
       same cluster instead of creating a second one. */ -}}
{{- $plan = append $plan (dict "name" "cloud-sync-install-id" "mode" "seed" "secret" "thoras-config-controller" "key" "cloud-sync-install-id" "generate" (dict "type" "uuid")) -}}
{{- /* Two entries, one join: they differ only in `field`. optional is required
       because neither key exists until that join succeeds. */ -}}
{{- $plan = append $plan (dict "name" "cloud-sync-cluster-key-id" "mode" "exchange" "secret" "thoras-config-controller" "key" "cloud-sync-cluster-key-id" "optional" true "exchange" (dict "kind" "console" "field" "id" "installId" "cloud-sync-install-id")) -}}
{{- $plan = append $plan (dict "name" "cloud-sync-cluster-key" "mode" "exchange" "secret" "thoras-config-controller" "key" "cloud-sync-cluster-key" "optional" true "exchange" (dict "kind" "console" "field" "token" "installId" "cloud-sync-install-id")) -}}
{{- end -}}

{{- /* thorasMcp may be missing entirely after `helm upgrade --reuse-values`. */ -}}
{{- $mcp := .Values.thorasMcp | default dict -}}
{{- if $mcp.enabled -}}
{{- $existing := ($mcp.auth).existingSecret | default dict -}}
{{- if $existing.secretName -}}
{{- $plan = append $plan (dict "name" "mcp-auth-token" "mode" "existing" "secret" $existing.secretName "key" $existing.secretKey) -}}
{{- else if ($mcp.auth).token -}}
{{- $plan = append $plan (dict "name" "mcp-auth-token" "mode" "values" "secret" "thoras-helm-values" "key" "mcp-auth-token" "value" $mcp.auth.token) -}}
{{- else -}}
{{- $plan = append $plan (dict "name" "mcp-auth-token" "mode" "seed" "secret" "thoras-config-controller" "key" "mcp-auth-token" "generate" (dict "type" "alphanumeric" "length" 32)) -}}
{{- end -}}
{{- end -}}

{{- /* Never seeded: Thoras issues the token for each cluster. telemetry may be
       missing entirely after `helm upgrade --reuse-values`. */ -}}
{{- if include "thoras.telemetryEnabled" . -}}
{{- $tel := .Values.telemetry -}}
{{- $existing := $tel.existingSecret | default dict -}}
{{- if $existing.secretName -}}
{{- $plan = append $plan (dict "name" "telemetry-token" "mode" "existing" "secret" $existing.secretName "key" $existing.secretKey) -}}
{{- else if $tel.token -}}
{{- $plan = append $plan (dict "name" "telemetry-token" "mode" "values" "secret" "thoras-helm-values" "key" "telemetry-token" "value" $tel.token) -}}
{{- else -}}
{{- fail "telemetry.enabled requires the cluster's telemetry token: set telemetry.token or telemetry.existingSecret.secretName" -}}
{{- end -}}
{{- end -}}

{{- toYaml $plan -}}
{{- end -}}

{{/*
"true" when a pre-5.0 Secret is still on the cluster and config-controller has
not adopted it yet: it is unannotated and its value is not in the managed
Secret. Empty otherwise, and always empty where `lookup` is unavailable
(helm template, Argo CD), which is why those upgrades from 4.x set
featureFlags.enableLegacySecretSeeding. See UPGRADE.md.

The result is cached on .Release because thoras.secretPlan runs once per
consumer, and uncached lookups would hit client-side API throttling.
Usage: include "thoras.legacySecretPending" (dict "root" . "secret" "api-client-secret" "managedKey" "api-client-secret")
*/}}
{{- define "thoras.legacySecretPending" -}}
{{- $release := .root.Release -}}
{{- $cache := get $release "thorasLegacySecretPending" | default dict -}}
{{- if not (hasKey $cache .secret) -}}
{{- $pending := false -}}
{{- $legacy := lookup "v1" "Secret" $release.Namespace .secret -}}
{{- if and $legacy (not (hasKey ($legacy.metadata.annotations | default dict) "thoras.ai/migrated-to")) -}}
{{- $managed := lookup "v1" "Secret" $release.Namespace "thoras-config-controller" -}}
{{- $pending = not (hasKey ((get $managed "data") | default dict) .managedKey) -}}
{{- end -}}
{{- $_ := set $cache .secret $pending -}}
{{- $_ := set $release "thorasLegacySecretPending" $cache -}}
{{- end -}}
{{- if get $cache .secret -}}true{{- end -}}
{{- end -}}

{{/*
"true" when the chart renders a pre-5.0 Secret and config-controller migrates
from it: the flag forces it, otherwise only while its migration is pending.
Usage: include "thoras.legacySecretRendered" (dict "root" . "secret" "api-client-secret" "managedKey" "api-client-secret")
*/}}
{{- define "thoras.legacySecretRendered" -}}
{{- if .root.Values.featureFlags.enableLegacySecretSeeding -}}true{{- else -}}{{- include "thoras.legacySecretPending" . -}}{{- end -}}
{{- end -}}

{{/*
Look up one entry in thoras.secretPlan. Fails when the value is unresolved,
which means the caller emitted a ref for a feature that is switched off.
Usage: include "thoras.secretPlanEntry" (dict "root" . "name" "api-client-secret") | fromYaml
*/}}
{{- define "thoras.secretPlanEntry" -}}
{{- $want := .name -}}
{{- $found := dict -}}
{{- range include "thoras.secretPlan" .root | fromYamlArray -}}
{{- if eq .name $want -}}
{{- $found = . -}}
{{- end -}}
{{- end -}}
{{- if not $found -}}
{{- fail (printf "thoras.secretPlanEntry: %q is not resolved; its feature is disabled" $want) -}}
{{- end -}}
{{- toYaml $found -}}
{{- end -}}

{{/*
Secret+key a consumer reads a logical value from.
Usage: {{- $ref := include "thoras.secretRef" (dict "root" . "name" "timescale-dsn") | fromYaml }}
*/}}
{{- define "thoras.secretRef" -}}
{{- $entry := include "thoras.secretPlanEntry" . | fromYaml -}}
name: {{ $entry.secret }}
key: {{ $entry.key }}
{{- end -}}

{{/*
Secret+key that carries the shared api-client secret.
Usage: {{- $ref := include "thoras.apiClientSecretRef" . | fromYaml }}
*/}}
{{- define "thoras.apiClientSecretRef" -}}
{{- include "thoras.secretRef" (dict "root" . "name" "api-client-secret") -}}
{{- end -}}

{{/*
Secret+key for the dashboard basic-auth password (htpasswd mode).
*/}}
{{- define "thoras.dashboardAuthPasswordRef" -}}
{{- include "thoras.secretRef" (dict "root" . "name" "dashboard-auth-password") -}}
{{- end -}}

{{/*
Secret+key for the oauth2-proxy cookie secret (htpasswd mode).
*/}}
{{- define "thoras.dashboardAuthCookieSecretRef" -}}
{{- include "thoras.secretRef" (dict "root" . "name" "dashboard-auth-cookie-secret") -}}
{{- end -}}

{{/*
Secret+key for the TimescaleDB DSN. Includes the database name only when the
customer supplied it; consumers append "/thoras" for the bundled database.
*/}}
{{- define "thoras.timescaleDsnRef" -}}
{{- include "thoras.secretRef" (dict "root" . "name" "timescale-dsn") -}}
{{- end -}}

{{/*
Secret+key for the bundled TimescaleDB superuser password. Unresolved under an
external TimescaleDB, where no chart-managed password exists.
*/}}
{{- define "thoras.timescalePasswordRef" -}}
{{- include "thoras.secretRef" (dict "root" . "name" "timescale-password") -}}
{{- end -}}

{{/*
Full env var for an optional credential, or nothing when it is unresolved.
Unset optional secrets must omit the var rather than bind a Secret key that
does not exist, which would wedge the pod in CreateContainerConfigError.
Wrap the call in `with` so an unresolved value emits no blank line.

Exchange entries carry `optional`, because their key genuinely does not exist
until the first join completes: without it every consumer would wedge until the
console answered, and forever if it never did.
*/}}
{{- define "thoras.optionalSecretEnv" -}}
{{- $want := .name -}}
{{- $env := .env -}}
{{- range include "thoras.secretPlan" .root | fromYamlArray -}}
{{- if eq .name $want -}}
- name: {{ $env }}
  valueFrom:
    secretKeyRef:
      name: {{ .secret }}
      key: {{ .key }}
      {{- if .optional }}
      optional: true
      {{- end }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Slack webhook env var, or nothing when no webhook is configured. "prefix" is
required: the Go services read SERVICE_-prefixed vars, the operator also needs
the unprefixed one.
Usage: {{- with include "thoras.slackEnv" (dict "root" . "prefix" "SERVICE_") }}{{- . | nindent 10 }}{{- end }}
*/}}
{{- define "thoras.slackEnv" -}}
{{- include "thoras.optionalSecretEnv" (dict "root" .root "name" "slack-webhook-url" "env" (printf "%sSLACK_WEBHOOK_URL" .prefix)) -}}
{{- end -}}

{{/*
Cloud-sync cluster key env var, or nothing when no key is configured.
Usage: {{- with include "thoras.cloudSyncEnv" (dict "root" . "prefix" "SERVICE_") }}{{- . | nindent 10 }}{{- end }}
*/}}
{{- define "thoras.cloudSyncEnv" -}}
{{- include "thoras.optionalSecretEnv" (dict "root" .root "name" "cloud-sync-cluster-key" "env" (printf "%sCLOUD_SYNC_CLUSTER_KEY" .prefix)) -}}
{{- end -}}

{{/*
Keys stored in `thoras-helm-values`: every logical value pinned in values.
Empty when the customer pinned nothing.
*/}}
{{- define "thoras.helmSecretValuesKeys" -}}
{{- $keys := dict -}}
{{- range include "thoras.secretPlan" . | fromYamlArray -}}
{{- if eq .mode "values" -}}
{{- $_ := set $keys .key .value -}}
{{- end -}}
{{- end -}}
{{- if $keys -}}
{{- toYaml $keys -}}
{{- end -}}
{{- end -}}

{{/*
Projected-volume sources exposing every non-seeded value to config-controller
as a file, so it never needs API read access to customer-managed Secrets.
Grouped by Secret name because one Secret commonly carries several keys. The
file name is the logical value name, matching `path` in the config file.
*/}}
{{- define "thoras.providedSecretSources" -}}
{{- $bySecret := dict -}}
{{- $order := list -}}
{{- range include "thoras.secretPlan" . | fromYamlArray -}}
{{- if or (eq .mode "existing") (eq .mode "values") -}}
{{- if not (hasKey $bySecret .secret) -}}
{{- $order = append $order .secret -}}
{{- $_ := set $bySecret .secret list -}}
{{- end -}}
{{- $_ := set $bySecret .secret (append (index $bySecret .secret) (dict "key" .key "path" .name)) -}}
{{- end -}}
{{- end -}}
{{- $sources := list -}}
{{- range $order -}}
{{- $sources = append $sources (dict "secret" (dict "name" . "optional" true "items" (index $bySecret .))) -}}
{{- end -}}
{{- if $sources -}}
{{- toYaml $sources -}}
{{- end -}}
{{- end -}}

{{/*
Body of `config-controller.yaml`. Mirrors thoras.secretPlan: existing and
values-pinned entries become `source: provided` file reads, seeded values
carry their generator and legacy migration sources.
*/}}
{{- define "thoras.configControllerConfig" -}}
{{- $cc := .Values.thorasConfigController -}}
version: v1
managedSecret: thoras-config-controller
values:
{{- range include "thoras.secretPlan" . | fromYamlArray }}
  - name: {{ .name }}
  {{- if eq .mode "seed" }}
    source: seed
    generate:
      {{- toYaml .generate | nindent 6 }}
    {{- with .migrateFrom }}
    migrateFrom:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    {{- with .validate }}
    validate:
      {{- toYaml . | nindent 6 }}
    {{- end }}
  {{- else if eq .mode "exchange" }}
    source: exchange
    exchange:
      {{- toYaml .exchange | nindent 6 }}
  {{- else }}
    source: provided
    path: /etc/thoras/provided/{{ .name }}
    consumedFrom:
      secret: {{ .secret }}
      key: {{ .key }}
  {{- end }}
{{- end }}
restart:
  order:
    {{- range $cc.restartOrder }}
    - {{ . }}
    {{- end }}
  exclude:
    {{- /* The controller does not hot-reload its own config; the chart rolls
           it with a checksum instead. */}}
    {{- range $cc.restartExclude }}
    - {{ . }}
    {{- end }}
{{- end -}}

{{/*
Secret+key refs for OIDC mode. Always read from the customer-managed Secret
(chart never generates these). Consumers should include only when
auth.mode == oidc; the secretName is required and gated by fail-guards in
thoras-helm-values-secret.yaml.
*/}}
{{- define "thoras.dashboardOidcClientIDRef" -}}
name: {{ .Values.thorasDashboard.auth.oidc.existingSecret.secretName }}
key: {{ .Values.thorasDashboard.auth.oidc.existingSecret.clientIDKey }}
{{- end -}}

{{- define "thoras.dashboardOidcClientSecretRef" -}}
name: {{ .Values.thorasDashboard.auth.oidc.existingSecret.secretName }}
key: {{ .Values.thorasDashboard.auth.oidc.existingSecret.clientSecretKey }}
{{- end -}}

{{- define "thoras.dashboardOidcCookieSecretRef" -}}
name: {{ .Values.thorasDashboard.auth.oidc.existingSecret.secretName }}
key: {{ .Values.thorasDashboard.auth.oidc.existingSecret.cookieSecretKey }}
{{- end -}}

{{/*
Resolve the api-client-secret enable flag with deprecation-aware alias.
Precedence: legacy featureFlags.enableSimpleAuthSecret wins if set;
otherwise apiClientSecret.enabled is used; defaults to true when unset.
Explicit values that conflict hard-fail. Returns the string "true" or
"false"; consumers should compare via `eq "true"`.

apiClientSecret.enabled is intentionally not defaulted in values.yaml so
that hasKey can distinguish user intent from the chart default.
*/}}
{{- define "thoras.apiClientEnabled" -}}
{{- $ff := .Values.featureFlags -}}
{{- $ac := .Values.apiClientSecret -}}
{{- $ffSet := hasKey $ff "enableSimpleAuthSecret" -}}
{{- $acSet := hasKey $ac "enabled" -}}
{{- if and $ffSet $acSet (ne (toString (index $ff "enableSimpleAuthSecret")) (toString $ac.enabled)) -}}
{{- fail "apiClientSecret.enabled conflicts with the deprecated featureFlags.enableSimpleAuthSecret; set only one" -}}
{{- end -}}
{{- if $ffSet -}}
{{- index $ff "enableSimpleAuthSecret" | ternary "true" "false" -}}
{{- else if $acSet -}}
{{- $ac.enabled | ternary "true" "false" -}}
{{- else -}}
true
{{- end -}}
{{- end -}}

{{/*
Keep the deprecated cluster_daily_cost dashboard extra working as an alias of
billed_cost. Older dashboard images read only cluster_daily_cost and newer ones
only billed_cost, so setting either writes both, whatever image the release
runs. Edits the map in place.
*/}}
{{- define "thoras.aliasBilledCostExtra" -}}
{{- $extras := . -}}
{{- $hasOld := hasKey $extras "cluster_daily_cost" -}}
{{- $hasNew := hasKey $extras "billed_cost" -}}
{{- if and $hasOld $hasNew (ne (toJson (index $extras "cluster_daily_cost")) (toJson (index $extras "billed_cost"))) -}}
{{- fail "thorasDashboard.extras.billed_cost conflicts with the deprecated thorasDashboard.extras.cluster_daily_cost; set only billed_cost" -}}
{{- end -}}
{{- if $hasNew -}}
{{- $_ := set $extras "cluster_daily_cost" (index $extras "billed_cost") -}}
{{- else if $hasOld -}}
{{- $_ := set $extras "billed_cost" (index $extras "cluster_daily_cost") -}}
{{- end -}}
{{- end -}}

{{/*
Simple auth env vars injected into every Thoras component. The enable flag is
always emitted so the components have an explicit "false"; the secret itself is
only bound when the flag is on. "prefix" is required and must be passed
explicitly (an empty string is falsey, so it cannot be defaulted): the Go
services read SERVICE_-prefixed vars, the forecaster reads them unprefixed.
Usage: {{- include "thoras.simpleAuthEnv" (dict "root" . "prefix" "SERVICE_") | nindent 10 }}
*/}}
{{- define "thoras.simpleAuthEnv" -}}
{{- $enabled := eq (include "thoras.apiClientEnabled" .root) "true" -}}
- name: {{ .prefix }}ENABLE_SIMPLE_AUTH_SECRET
  value: {{ $enabled | ternary "true" "false" | quote }}
{{- if $enabled }}
{{- $ref := include "thoras.apiClientSecretRef" .root | fromYaml }}
- name: {{ .prefix }}SIMPLE_AUTH_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $ref.name }}
      key: {{ $ref.key }}
{{- end }}
{{- end -}}

{{/*
PodDisruptionBudget for a component. Renders nothing when pdb.enabled is falsey.
Spec precedence: minAvailable wins if set, else maxUnavailable, else defaults to
maxUnavailable: 1. Uses kindIs "invalid" so an explicit 0 is honored.
Usage: include "thoras.pdb" (dict "root" . "pdb" .Values.thorasWorker.pdb
         "name" "thoras-worker" "app" "thoras-worker"
         "labels" .Values.thorasWorker.labels)
*/}}
{{- define "thoras.pdb" -}}
{{- if .pdb.enabled -}}
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ .name }}
  namespace: {{ .root.Release.Namespace }}
  labels:
    {{- include "thoras.resourceLabels" (dict "root" .root "component" .labels) | nindent 4 }}
spec:
  {{- if not (kindIs "invalid" .pdb.minAvailable) }}
  minAvailable: {{ .pdb.minAvailable }}
  {{- else if not (kindIs "invalid" .pdb.maxUnavailable) }}
  maxUnavailable: {{ .pdb.maxUnavailable }}
  {{- else }}
  maxUnavailable: 1
  {{- end }}
  {{- if semverCompare ">=1.27-0" .root.Capabilities.KubeVersion.Version }}
  # Without this, unready pods block node drains whenever the budget is spent.
  unhealthyPodEvictionPolicy: AlwaysAllow
  {{- end }}
  selector:
    matchLabels:
      app: {{ .app }}
{{- end -}}
{{- end -}}

{{/*
Topology spread constraints - component list takes precedence over the global list.
A non-empty component list fully replaces the global one; lists are not merged.
Usage: include "thoras.topologySpreadConstraints" (dict "root" . "component" .Values.thorasWorker.topologySpreadConstraints)
*/}}
{{- define "thoras.topologySpreadConstraints" -}}
{{- $constraints := .component | default .root.Values.topologySpreadConstraints }}
{{- with $constraints -}}
topologySpreadConstraints:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{/*
Scheduling constraints for the chart's hook jobs (webhook cert-gen, pre-delete).
Global nodeSelector and tolerations always apply, as they do on the deployments -
affinity alone cannot place a hook on a tainted node pool. Global affinity applies
only when the operator opts into it. The jobs are one-shot, so they carry neither a
default nor a component-specific affinity.
Usage:
  {{- with (include "thoras.hookJobScheduling" . | trim) }}
  {{- . | nindent 6 }}
  {{- end }}
*/}}
{{- define "thoras.hookJobScheduling" -}}
{{- with .Values.nodeSelector }}
nodeSelector:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- if .Values.thorasOperator.useGlobalAffinity }}
{{- with .Values.affinity }}
affinity:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Nil-safe thorasOperator.webhookCertGen.certManager.enabled ("true" or "").
Releases older than the certManager block (chart < 4.124.0) upgraded with
--reuse-values have no certManager key, so a direct traversal panics.
*/}}
{{- define "thoras.webhookCertManagerEnabled" -}}
{{- if ((.Values.thorasOperator.webhookCertGen).certManager).enabled -}}true{{- end -}}
{{- end -}}

{{/*
True when components reach the bundled TimescaleDB over TLS ("true" or "").
Always off under an external TimescaleDB. Nil-safe for --reuse-values.
*/}}
{{- define "thoras.timescaleTlsEnabled" -}}
{{- $tls := (.Values.metricsCollector.timescale).tls | default dict -}}
{{- if and $tls.enabled (not (include "thoras.externalTimescaleEnabled" .)) -}}
true
{{- end -}}
{{- end -}}

{{/* Server certificate and key mount for the timescaledb container. */}}
{{- define "thoras.timescaleTlsServerDir" -}}/etc/thoras/timescale-tls{{- end -}}

{{/* CA file mounted into consumers. */}}
{{- define "thoras.timescaleCaFile" -}}/etc/thoras/timescale-ca/ca.crt{{- end -}}

{{/* Query string appended to the bundled DSN, or empty without TLS. */}}
{{- define "thoras.timescaleDsnParams" -}}
{{- if include "thoras.timescaleTlsEnabled" . -}}
?sslmode={{ .Values.metricsCollector.timescale.tls.sslmode | default "verify-full" }}&sslrootcert={{ include "thoras.timescaleCaFile" . }}
{{- end -}}
{{- end -}}

{{/*
Volume and mount exposing only ca.crt of the server Secret to a consumer, or
nothing without TLS.
Usage: {{- with include "thoras.timescaleCaVolume" . }}{{- . | nindent 6 }}{{- end }}
*/}}
{{- define "thoras.timescaleCaVolume" -}}
{{- if include "thoras.timescaleTlsEnabled" . }}
- name: timescale-ca
  secret:
    secretName: thoras-timescale-tls
    items:
      - key: ca.crt
        path: ca.crt
{{- end -}}
{{- end -}}

{{- define "thoras.timescaleCaVolumeMount" -}}
{{- if include "thoras.timescaleTlsEnabled" . }}
- name: timescale-ca
  mountPath: {{ include "thoras.timescaleCaFile" . | dir }}
  readOnly: true
{{- end -}}
{{- end -}}

{{/* Loopback port for nginx behind the oauth2-proxy sidecar. */}}
{{- define "thoras.dashboard.internalNginxPort" -}}8181{{- end -}}

{{/* Hook resources share a name across kinds and must fit the DNS label limit. */}}
{{- define "thoras.pauseStateMigrationName" -}}
{{- printf "%s-pause-state-migration" .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Argo dependency hooks stay until the next sync so the Job can use them. */}}
{{- define "thoras.pauseStateMigrationAnnotations" -}}
helm.sh/hook: pre-install,pre-upgrade
helm.sh/hook-weight: {{ .weight | quote }}
helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded
argocd.argoproj.io/hook-delete-policy: BeforeHookCreation{{ if .job }},HookSucceeded{{ end }}
{{- end -}}

{{/*
True when FIPS mode is on ("true" or ""). Nil-safe for --reuse-values.
*/}}
{{- define "thoras.fipsEnabled" -}}
{{- if eq (toString (.Values.fips).enabled) "true" -}}true{{- end -}}
{{- end -}}

{{/*
Resolved tag for a Thoras image: the component override, else thorasVersion.
FIPS mode appends -fips unless the tag already ends in it, and rejects digests.
Usage: {{ include "thoras.imageTag" (dict "root" . "tag" .Values.thorasWorker.imageTag) }}
*/}}
{{- define "thoras.imageTag" -}}
{{- $tag := default .root.Values.thorasVersion .tag -}}
{{- $fips := include "thoras.fipsEnabled" .root -}}
{{- if and $fips (contains "@" (toString $tag)) -}}
{{- fail (printf "fips.enabled does not support image digests (got %q): a digest can't take the -fips suffix and may point at a non-FIPS image; set a plain tag" (toString $tag)) -}}
{{- end -}}
{{- if and $fips (not (hasSuffix "-fips" (toString $tag))) -}}
{{- printf "%v-fips" $tag -}}
{{- else -}}
{{- $tag -}}
{{- end -}}
{{- end -}}

{{/*
Env entries for Go containers in FIPS mode, or empty. Rendered before
thoras.globalEnv so a user-supplied GODEBUG in `env` wins.
*/}}
{{- define "thoras.fipsGoEnv" -}}
{{- if include "thoras.fipsEnabled" . -}}
- name: GODEBUG
  value: fips140=on
{{- end -}}
{{- end -}}

{{/*
Values stored by a release that predates podEligibilityMaxWarmup have no key,
so fall back to the default; an explicit 0 must still render as "0".
*/}}
{{- define "thoras.podEligibilityMaxWarmup" -}}
{{- $warmup := .Values.thorasForecast.podEligibilityMaxWarmup -}}
{{- if kindIs "invalid" $warmup -}}2h{{- else -}}{{ toString $warmup }}{{- end -}}
{{- end }}

{{/*
Port of gpu.prometheus.url, for the GPU worker's NetworkPolicy egress: the
explicit port, else 443 for https and 80 for http. Empty when the URL is empty.
Fails on a URL that is not http(s) with a host.
*/}}
{{- define "thoras.gpuPrometheusPort" -}}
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

{{/* Name of the GPU database Deployment, Service and pod label. */}}
{{- define "thoras.gpuDatabaseName" -}}thoras-gpu-database{{- end -}}

{{/* Database the GPU worker and api-server use on the GPU database. */}}
{{- define "thoras.gpuDatabaseDbName" -}}gpu{{- end -}}

{{/*
Size of the GPU database PVC. gpu.database.persistence.size when set, else
gpu.maxStorageMB plus 50% headroom, rounded up to whole Gi. Fails on a size
below gpu.maxStorageMB plus 25%, which leaves no room for WAL and compression
work once the tables reach the cap, and on gpu.maxStorageMB 0, which leaves
the disk with no cap at all. Nil-safe for --reuse-values.
*/}}
{{- define "thoras.gpuDatabasePvcSize" -}}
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

{{/*
Combinations the GPU database does not support. Called from its templates.
*/}}
{{- define "thoras.gpuDatabaseChecks" -}}
{{- if include "thoras.fipsEnabled" . -}}
{{- fail "gpu.enabled is not supported with fips.enabled: the GPU database runs the bundled TimescaleDB image, which has no FIPS build. Turn gpu.enabled off" -}}
{{- end -}}
{{- $_ := include "thoras.gpuDatabasePvcSize" . -}}
{{- end -}}
