{{- define "thoras-gpu.workerDeployment" }}
{{- $root := .root }}
{{- $c := .c }}
{{- $h := $c.helpers }}
{{- $gpu := $root.Values.gpu | default dict }}
{{- $w := $gpu.worker | default dict }}
{{- $name := $c.workerName }}
{{- $_ := include "thoras-gpu.prometheusPort" $root }}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $name }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" $h) (dict "root" $root) | nindent 4 }}
spec:
  replicas: {{ dig "replicas" 1 $w }}
  {{- /* Recreate, so an upgrade never runs two collectors at once. */}}
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: {{ $name }}
  template:
    metadata:
      labels:
        app: {{ $name }}
        {{- with include (printf "%s.componentLabels" $h) (dict "root" $root) }}
        {{- . | trim | nindent 8 }}
        {{- end }}
      {{- $podAnnotations := include (printf "%s.podAnnotations" $h) (dict "root" $root) }}
      {{- if or $c.monitorConfig $root.Values.thorasWorker.prometheus.enabled $podAnnotations }}
      annotations:
        {{- if $c.monitorConfig }}
        checksum/config: {{ include (printf "%s.monitorConfigData" $h) $root | sha256sum }}
        {{- end }}
        {{- if $root.Values.thorasWorker.prometheus.enabled }}
        prometheus.io/scrape: "true"
        prometheus.io/path: "/metrics"
        prometheus.io/port: {{ $root.Values.thorasWorker.prometheus.port | quote }}
        {{- end }}
        {{- with $podAnnotations }}
          {{- . | trim | nindent 8 }}
        {{- end }}
      {{- end }}
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534 # user: nobody
        seccompProfile:
          type: RuntimeDefault
      serviceAccountName: {{ $name }}
      {{- if and $root.Values.imageCredentials.imagePullSecretInDeployment $root.Values.imageCredentials.secretRef }}
      imagePullSecrets:
      - name: {{ $root.Values.imageCredentials.secretRef }}
      {{- end }}
      {{- $caVolume := include (printf "%s.timescaleCaVolume" $h) $root }}
      {{- if or $c.monitorConfig $caVolume }}
      volumes:
      {{- end }}
      {{- if $c.monitorConfig }}
      - name: monitor-config
        configMap:
          name: thoras-monitor-config
      - name: system-config
        configMap:
          name: thoras-operator-system-config
          optional: true
      {{- end }}
      {{- with $caVolume }}{{- . | nindent 6 }}{{- end }}
      containers:
      - image: {{ $root.Values.imageCredentials.registry }}/services:{{ include (printf "%s.imageTag" $h) (dict "root" $root "tag" $root.Values.thorasWorker.imageTag) }}
        imagePullPolicy: "{{ $root.Values.imagePullPolicy }}"
        name: {{ $name }}
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
        command: ["/app/worker"]
        # Also set by SERVICE_GPU_COLLECTOR_ONLY. As an argument, an image
        # without the flag exits at start instead of running as a full worker.
        args: ["--gpu-collector-only"]
        env:
          {{- if $c.monitorConfig }}
          - name: SERVICE_SYSTEM_CONFIG_PATH
            value: /app/system-config/system-config.yaml
          {{- end }}
          {{- /* The GPU database only: this worker never connects to the Thoras database. */}}
          {{- $dsn := include (printf "%s.secretRef" $h) (dict "root" $root "name" "gpu-timescale-dsn") | fromYaml }}
          - name: GPU_DATABASE_HOST
            valueFrom:
              secretKeyRef:
                name: {{ $dsn.name }}
                key: {{ $dsn.key }}
          - name: SERVICE_POSTGRESQL_DSN
            value: "$(GPU_DATABASE_HOST)/{{ $c.databaseDbName }}{{ include (printf "%s.timescaleDsnParams" $h) $root }}"
          - name: SERVICE_POSTGRESQL_MAX_CONNS
            value: {{ dig "postgresqlMaxConns" 4 $w | int | quote }}
          - name: SERVICE_POSTGRESQL_MAX_CONN_IDLE_TIME
            value: {{ coalesce $root.Values.thorasWorker.postgresql.maxConnIdleTime $root.Values.postgresql.maxConnIdleTime | quote }}
          - name: SERVICE_POSTGRESQL_MAX_CONN_LIFETIME
            value: {{ coalesce $root.Values.thorasWorker.postgresql.maxConnLifetime $root.Values.postgresql.maxConnLifetime | quote }}
          - name: "SERVICE_LOG_LEVEL"
            value: {{ default $root.Values.logLevel $root.Values.thorasWorker.logLevel }}
          {{- with include (printf "%s.telemetryEnv" $h) $root }}{{- . | nindent 10 }}{{- end }}
          - name: SERVICE_CLUSTER_NAME
            value: "{{ $root.Values.cluster.name }}"
          - name: SERVICE_QUERIES_PER_SECOND
            value: {{ $root.Values.thorasWorker.queriesPerSecond | default $root.Values.queriesPerSecond | quote }}
          - name: SERVICE_THORAS_NAMESPACE
            valueFrom:
              fieldRef:
                fieldPath: metadata.namespace
          - name: SERVICE_CHART_VERSION
            value: {{ $root.Chart.Version | quote }}
          - name: SERVICE_PLATFORM_VERSION
            value: {{ $root.Values.thorasVersion | quote }}
          - name: SERVICE_PORT
            value: {{ $root.Values.thorasWorker.prometheus.port | quote }}
          - name: SERVICE_POD_NAME
            valueFrom:
              fieldRef:
                fieldPath: metadata.name
          - name: SERVICE_SHOULD_MIGRATE_ON_START
            value: "true"
          - name: SERVICE_MIGRATIONS_DIR
            value: ./db/migrations-gpu
          - name: SERVICE_TIMESCALE_EXTENSION_VERSION
            value: {{ $root.Values.metricsCollector.timescale.extensionVersion | quote }}
          - name: SERVICE_ENABLE_GPU_COLLECTOR
            value: "true"
          - name: SERVICE_GPU_COLLECTOR_ONLY
            value: "true"
          - name: SERVICE_GPU_PROMETHEUS_URL
            value: {{ dig "prometheus" "url" "" $gpu | quote }}
          - name: SERVICE_GPU_COLLECTION_INTERVAL
            value: {{ dig "collectionInterval" "5m" $gpu | quote }}
          - name: SERVICE_GPU_RETENTION
            value: {{ dig "retention" "1440h" $gpu | quote }}
          - name: SERVICE_GPU_MAX_STORAGE_MB
            value: {{ dig "maxStorageMB" 2048 $gpu | int | quote }}
          {{- if $c.export }}
          {{- /* An environment variable, not an argument: an image without the export keeps collecting. */}}
          - name: SERVICE_ENABLE_GPU_EXPORT
            value: "true"
          {{- with $c.exportAuthSecret }}
          {{- $auth := include (printf "%s.secretRef" $h) (dict "root" $root "name" .) | fromYaml }}
          - name: SERVICE_GPU_EXPORT_AUTH_SECRET
            valueFrom:
              secretKeyRef:
                name: {{ $auth.name }}
                key: {{ $auth.key }}
          {{- end }}
          {{- end }}
          {{- with include (printf "%s.fipsGoEnv" $h) $root }}{{- . | nindent 10 }}{{- end }}
          {{- with include (printf "%s.globalEnv" $h) $root }}{{- . | nindent 10 }}{{- end }}
        ports:
          - name: http-metrics
            containerPort: {{ $root.Values.thorasWorker.prometheus.port }}
        startupProbe:
          httpGet:
            path: /health
            port: http-metrics
          periodSeconds: 10
          failureThreshold: 30
          timeoutSeconds: 2
        {{- /* Only readiness uses /ready, which also fails on conditions a restart cannot fix, such as a database outage. */}}
        readinessProbe:
          httpGet:
            path: /ready
            port: http-metrics
          periodSeconds: 10
          failureThreshold: 3
          timeoutSeconds: 2
        livenessProbe:
          httpGet:
            path: /health
            port: http-metrics
          periodSeconds: 30
          failureThreshold: 3
          timeoutSeconds: 2
        resources:
          {{- with $w.resources }}
          {{- toYaml . | nindent 10 }}
          {{- else }}
          requests:
            cpu: 100m
            memory: 512Mi
          limits:
            memory: 2Gi
          {{- end }}
        {{- $caMount := include (printf "%s.timescaleCaVolumeMount" $h) $root }}
        {{- if or $c.monitorConfig $caMount }}
        volumeMounts:
        {{- end }}
        {{- if $c.monitorConfig }}
        - name: monitor-config
          mountPath: /app/config.yaml
          subPath: config.yaml
          readOnly: true
        - name: system-config
          mountPath: /app/system-config
          readOnly: true
        {{- end }}
        {{- with $caMount }}{{- . | nindent 8 }}{{- end }}
      {{- with mustMerge (deepCopy ($w.nodeSelector | default dict)) ($root.Values.nodeSelector | default dict) }}
      nodeSelector:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with concat ($root.Values.tolerations | default list) ($w.tolerations | default list) }}
      tolerations:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $root.Values.affinity }}
      affinity:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $root.Values.priorityClassName }}
      priorityClassName: {{ . }}
      {{- end }}
      {{- include (printf "%s.topologySpreadConstraints" $h) (dict "root" $root) | nindent 6 }}
{{- end }}

{{- define "thoras-gpu.workerServiceAccount" }}
{{- $root := .root }}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  labels:
    {{- include (printf "%s.resourceLabels" .c.helpers) (dict "root" $root) | nindent 4 }}
  name: {{ .c.workerName }}
  namespace: {{ $root.Release.Namespace }}
imagePullSecrets:
{{- if $root.Values.imageCredentials.secretRef }}
  - name: {{ $root.Values.imageCredentials.secretRef }}
{{- else }}
  - name: {{ .c.registrySecretName }}
{{- end }}
{{- end }}

{{- define "thoras-gpu.workerService" }}
{{- $root := .root }}
---
apiVersion: v1
kind: Service
metadata:
  name: {{ .c.workerName }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    app: {{ .c.workerName }}
    {{- include (printf "%s.resourceLabels" .c.helpers) (dict "root" $root) | nindent 4 }}
spec:
  ports:
  - name: http-metrics
    port: {{ $root.Values.thorasWorker.prometheus.port }}
    protocol: TCP
    targetPort: {{ $root.Values.thorasWorker.prometheus.port }}
  selector:
    app: {{ .c.workerName }}
{{- end }}

{{- define "thoras-gpu.workerServiceMonitor" }}
{{- $root := .root }}
---
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: {{ .c.workerName }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" .c.helpers) (dict "root" $root) | nindent 4 }}
    {{- with $root.Values.serviceMonitor.additionalLabels }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
spec:
  selector:
    matchLabels:
      app: {{ .c.workerName }}
  endpoints:
    - port: http-metrics
      path: /metrics
      {{- with $root.Values.serviceMonitor.interval }}
      interval: {{ . }}
      {{- end }}
{{- end }}

{{- /* Read-only and cluster-wide even with rbac.namespaces: Nodes, NodeClaims and NodePools are cluster-scoped, and GPU pods and their events can be in any namespace. Never add a write verb here; GPU collection must not change the cluster. */}}
{{- define "thoras-gpu.workerRbac" }}
{{- $root := .root }}
{{- $c := .c }}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: {{ $c.clusterRoleName }}
  labels:
    {{- include (printf "%s.resourceLabels" $c.helpers) (dict "root" $root) | nindent 4 }}
rules:
- apiGroups:
  - ""
  resources:
  - nodes
  - pods
  - events
  verbs:
  - get
  - list
  - watch
- apiGroups:
  - karpenter.sh
  resources:
  - nodeclaims
  - nodepools
  verbs:
  - get
  - list
  - watch
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: {{ $c.clusterRoleName }}
  labels:
    {{- include (printf "%s.resourceLabels" $c.helpers) (dict "root" $root) | nindent 4 }}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: {{ $c.clusterRoleName }}
subjects:
- kind: ServiceAccount
  name: {{ $c.workerName }}
  namespace: {{ $root.Release.Namespace }}
{{- end }}

{{- define "thoras-gpu.workerNetworkPolicy" }}
{{- $root := .root }}
{{- $c := .c }}
{{- $h := $c.helpers }}
{{- $gpu := $root.Values.gpu | default dict }}
{{- $flavor := include (printf "%s.networkPolicyFlavor" $h) $root }}
{{- $promPort := include "thoras-gpu.prometheusPort" $root }}
{{- $extraEgress := dig "worker" "extraEgressRules" list $gpu }}
{{- $extraIngress := dig "worker" "extraIngressRules" list $gpu }}
{{- if eq $flavor "kubernetes" }}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ $c.workerPolicyName }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" $h) (dict "root" $root) | nindent 4 }}
spec:
  podSelector:
    matchLabels:
      app: {{ $c.workerName }}
  policyTypes:
  - Ingress
  - Egress
  ingress:
  # Allow all ingress from pods within the same namespace
  - from:
    - podSelector: {}
  {{- with $extraIngress }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
  egress:
  # Allow all egress to pods within the same namespace
  - to:
    - podSelector: {}
  # Allow access to the Kubernetes API server
  {{- include (printf "%s.apiServerEgressRule" $h) $root | nindent 2 }}
  # Allow DNS resolution
  - to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
      podSelector:
        matchLabels:
          k8s-app: kube-dns
    ports:
    - port: 53
      protocol: UDP
    - port: 53
      protocol: TCP
  {{- if $promPort }}
  # gpu.prometheus.url may be in any namespace or outside the cluster, and a
  # policy can't match a hostname, so this names only its port.
  - ports:
    - port: {{ $promPort }}
      protocol: TCP
  {{- end }}
  {{- with $extraEgress }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
{{- else if eq $flavor "cilium" }}
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: {{ $c.workerPolicyName }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" $h) (dict "root" $root) | nindent 4 }}
spec:
  endpointSelector:
    matchLabels:
      app: {{ $c.workerName }}
  ingress:
  # Allow all ingress from endpoints within the same namespace
  - fromEndpoints:
    - {}
  {{- with $extraIngress }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
  egress:
  # Allow all egress to endpoints within the same namespace
  - toEndpoints:
    - {}
  # Allow access to the Kubernetes API server
  - toEntities:
    - kube-apiserver
  # Allow DNS resolution
  - toEndpoints:
    - matchLabels:
        k8s:k8s-app: kube-dns
        k8s:io.kubernetes.pod.namespace: kube-system
    toPorts:
    - ports:
      - port: "53"
        protocol: ANY
      rules:
        dns:
        - matchPattern: "*"
  {{- if $promPort }}
  # gpu.prometheus.url may be in any namespace or outside the cluster, and a
  # policy can't match a hostname, so this names only its port.
  - toEntities:
    - all
    toPorts:
    - ports:
      - port: {{ $promPort | quote }}
        protocol: TCP
  {{- end }}
  {{- with $extraEgress }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
{{- end }}
{{- end }}
