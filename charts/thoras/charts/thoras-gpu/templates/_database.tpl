{{- define "thoras-gpu.databaseDeployment" }}
{{- $root := .root }}
{{- $c := .c }}
{{- $h := $c.helpers }}
{{- $gpu := $root.Values.gpu | default dict }}
{{- $db := $gpu.database | default dict }}
{{- $name := $c.databaseName }}
{{- $ts := $root.Values.metricsCollector.timescale }}
{{- $port := $ts.containerPort | int }}
{{- /* TLS follows the bundled database's: the server certificate carries this Service's names too. */}}
{{- $tls := include (printf "%s.timescaleTlsEnabled" $h) $root }}
{{- $tlsDir := include (printf "%s.timescaleTlsServerDir" $h) $root }}
{{- $image := printf "%s/%s:%s" $root.Values.imageCredentials.registry $ts.image $ts.imageTag }}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $name }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" $h) (dict "root" $root) | nindent 4 }}
spec:
  replicas: 1
  {{- /* Recreate: the ReadWriteOnce volume can't be mounted by two pods on different nodes. */}}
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
      {{- /* The bundled database's disruption protection applies here too. */}}
      {{- $protect := dict }}
      {{- $dp := $root.Values.metricsCollector.disruptionProtection | default dict }}
      {{- if dig "clusterAutoscaler" false $dp }}
        {{- $_ := set $protect "cluster-autoscaler.kubernetes.io/safe-to-evict" "false" }}
      {{- end }}
      {{- if dig "karpenter" false $dp }}
        {{- $_ := set $protect "karpenter.sh/do-not-disrupt" "true" }}
      {{- end }}
      {{- with include (printf "%s.podAnnotations" $h) (dict "root" $root "defaults" $protect) }}
      annotations:
        {{- . | trim | nindent 8 }}
      {{- end }}
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      terminationGracePeriodSeconds: 120
      serviceAccountName: {{ $name }}
      automountServiceAccountToken: false
      {{- if and $root.Values.imageCredentials.imagePullSecretInDeployment $root.Values.imageCredentials.secretRef }}
      imagePullSecrets:
      - name: {{ $root.Values.imageCredentials.secretRef }}
      {{- end }}
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: {{ $name }}-data
      {{- if $tls }}
        - name: timescale-tls
          secret:
            secretName: thoras-timescale-tls
            {{- /* fsGroup yields root:1000 0640, accepted by postgres. */}}
            defaultMode: 0640
            items:
              - key: tls.crt
                path: tls.crt
              - key: tls.key
                path: tls.key
      {{- end }}
      containers:
      - image: {{ $image }}
        name: timescaledb
        imagePullPolicy: "{{ $root.Values.imagePullPolicy }}"
        lifecycle:
          {{- /* POSTGRES_PASSWORD applies only when the volume is first initialized, so set it on
                 every start: a re-seeded password then heals instead of locking the clients out.
                 Over the local socket, which the image trusts. Bounded, and never fails the container. */}}
          postStart:
            exec:
              command:
                - /bin/sh
                - -c
                - |
                  for i in $(seq 1 60); do
                    if pg_isready -U postgres -q; then
                      psql -U postgres -d postgres -qAtc "ALTER USER postgres WITH PASSWORD '${POSTGRES_PASSWORD}'" >/dev/null 2>&1 && exit 0
                    fi
                    sleep 2
                  done
                  exit 0
          preStop:
            exec:
              command: ["pg_ctl", "stop", "-m", "fast"]
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
        command: ["docker-entrypoint.sh"]
        args:
          {{- /* Sized to keep WAL inside the PVC's headroom over gpu.maxStorageMB (a soft limit); postgres's default max_wal_size is 1GB. */}}
          - -c
          - max_wal_size=256MB
          - -c
          - min_wal_size=64MB
        {{- if $tls }}
          - -c
          - ssl=on
          - -c
          - ssl_cert_file={{ $tlsDir }}/tls.crt
          - -c
          - ssl_key_file={{ $tlsDir }}/tls.key
        {{- end }}
        ports:
        - containerPort: {{ $port }}
          name: postgres
        env:
          {{- $password := include (printf "%s.secretRef" $h) (dict "root" $root "name" "gpu-timescale-password") | fromYaml }}
          {{- /* Applied only when the volume is first initialized; the seeded password is never rotated. */}}
          - name: POSTGRES_PASSWORD
            valueFrom:
              secretKeyRef:
                name: {{ $password.name }}
                key: {{ $password.key }}
          - name: POSTGRES_DB
            value: {{ $c.databaseDbName }}
          - name: PGDATA
            value: /var/lib/share/postgresql
          {{- /* postgres, its hooks and pg_isready read PGPORT, so they use the port the Service targets. */}}
          - name: PGPORT
            value: {{ $port | quote }}
          {{- with include (printf "%s.globalEnv" $h) $root }}{{- . | nindent 10 }}{{- end }}
        resources:
          {{- with $db.resources }}
          {{- toYaml . | nindent 10 }}
          {{- else }}
          requests:
            cpu: 100m
            memory: 256Mi
          limits:
            memory: 512Mi
          {{- end }}
        startupProbe:
          exec:
            command: ["pg_isready", "-U", "postgres"]
          periodSeconds: 5
          failureThreshold: 60
          timeoutSeconds: 2
        readinessProbe:
          exec:
            command: ["pg_isready", "-U", "postgres"]
          periodSeconds: 5
          failureThreshold: 3
          timeoutSeconds: 2
        livenessProbe:
          exec:
            command: ["pg_isready", "-U", "postgres"]
          periodSeconds: 10
          failureThreshold: 6
          timeoutSeconds: 10
        volumeMounts:
          - name: data
            mountPath: /var/lib/share
        {{- if $tls }}
          - name: timescale-tls
            mountPath: {{ $tlsDir }}
            readOnly: true
        {{- end }}
      {{- if $tls }}
      {{- /* postgres reloads ssl files on SIGHUP; the image's STOPSIGNAL is SIGINT. */}}
      - name: timescale-tls-reload
        image: {{ $image }}
        imagePullPolicy: "{{ $root.Values.imagePullPolicy }}"
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop: [ALL]
        command: ["/bin/sh", "-c"]
        args:
          - |
            trap 'exit 0' TERM INT
            dir={{ $tlsDir }}
            last=""
            while :; do
              cur=$(readlink "$dir/..data")
              if [ "$cur" != "$last" ] && psql -h localhost -U postgres -qAtc 'select pg_reload_conf()' >/dev/null; then
                echo "server certificate $cur loaded; postgres reloaded"
                last=$cur
              fi
              sleep 30 & wait $!
            done
        env:
          - name: PGCONNECT_TIMEOUT
            value: "5"
          - name: PGPORT
            value: {{ $port | quote }}
          {{- with include (printf "%s.globalEnv" $h) $root }}{{- . | nindent 10 }}{{- end }}
        {{- with (($ts.tls).reload).resources }}
        resources: {{ . | toYaml | nindent 10 }}
        {{- end }}
        volumeMounts:
          - name: timescale-tls
            mountPath: {{ $tlsDir }}
            readOnly: true
      {{- end }}
      {{- with $root.Values.nodeSelector }}
      nodeSelector:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $root.Values.tolerations }}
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

{{- define "thoras-gpu.databaseService" }}
{{- $root := .root }}
{{- $name := .c.databaseName }}
{{- $port := $root.Values.metricsCollector.timescale.containerPort | int }}
---
apiVersion: v1
kind: Service
metadata:
  name: {{ $name }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" .c.helpers) (dict "root" $root) | nindent 4 }}
spec:
  ports:
  - name: postgres
    port: {{ $port }}
    protocol: TCP
    targetPort: {{ $port }}
  selector:
    app: {{ $name }}
{{- end }}

{{- /* Carries the registry pull secret for the database image; it gets no RBAC and its pods mount no token. */}}
{{- define "thoras-gpu.databaseServiceAccount" }}
{{- $root := .root }}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  labels:
    {{- include (printf "%s.resourceLabels" .c.helpers) (dict "root" $root) | nindent 4 }}
  name: {{ .c.databaseName }}
  namespace: {{ $root.Release.Namespace }}
imagePullSecrets:
{{- if $root.Values.imageCredentials.secretRef }}
  - name: {{ $root.Values.imageCredentials.secretRef }}
{{- else }}
  - name: {{ .c.registrySecretName }}
{{- end }}
{{- end }}

{{- /* Kept when the GPU database is turned off and on uninstall, so GPU data survives them. Helm leaves a kept
       object's ownership labels and annotations in place, so re-enabling in the same release and namespace adopts
       it with its data. Argo CD ignores helm.sh/resource-policy, so its own sync options keep the claim there. */}}
{{- define "thoras-gpu.databasePvc" }}
{{- $root := .root }}
{{- $db := ($root.Values.gpu | default dict).database | default dict }}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: {{ .c.databaseName }}-data
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" .c.helpers) (dict "root" $root) | nindent 4 }}
  annotations:
    helm.sh/resource-policy: keep
    argocd.argoproj.io/sync-options: Prune=false,Delete=false
spec:
  {{- /* Falls back to the bundled database's class, which an install that already runs a PVC has proven to work. */}}
  {{- with dig "persistence" "storageClassName" "" $db | default (($root.Values.metricsCollector).persistence).storageClassName }}
  storageClassName: {{ . }}
  {{- end }}
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: {{ include "thoras-gpu.databasePvcSize" $root }}
{{- end }}

{{- /* Ingress only: postgres opens no connections, and its clients' policies already allow egress within the namespace. */}}
{{- define "thoras-gpu.databaseNetworkPolicy" }}
{{- $root := .root }}
{{- $c := .c }}
{{- $flavor := include (printf "%s.networkPolicyFlavor" $c.helpers) $root }}
{{- $port := $root.Values.metricsCollector.timescale.containerPort | int }}
{{- if eq $flavor "kubernetes" }}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ $c.databasePolicyName }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" $c.helpers) (dict "root" $root) | nindent 4 }}
spec:
  podSelector:
    matchLabels:
      app: {{ $c.databaseName }}
  policyTypes:
  - Ingress
  ingress:
  # {{ $c.databaseClientsComment }}
  - from:
    {{- range $c.databaseClients }}
    - podSelector:
        matchLabels:
          app: {{ . }}
    {{- end }}
    ports:
    - port: {{ $port }}
      protocol: TCP
{{- else if eq $flavor "cilium" }}
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: {{ $c.databasePolicyName }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include (printf "%s.resourceLabels" $c.helpers) (dict "root" $root) | nindent 4 }}
spec:
  endpointSelector:
    matchLabels:
      app: {{ $c.databaseName }}
  ingress:
  # {{ $c.databaseClientsComment }}
  - fromEndpoints:
    {{- range $c.databaseClients }}
    - matchLabels:
        app: {{ . }}
    {{- end }}
    toPorts:
    - ports:
      - port: {{ $port | quote }}
        protocol: TCP
{{- end }}
{{- end }}
