# Thoras

Thoras is an ML-powered platform that helps SRE teams view the future of their Kubernetes workloads.

This Helm Chart installs [Thoras](https://www.thoras.ai) onto Kubernetes.

![Version: 5.25.0](https://img.shields.io/badge/Version-5.25.0-informational?style=flat-square) ![AppVersion: 4.144.0](https://img.shields.io/badge/AppVersion-4.144.0-informational?style=flat-square)

## Requirements

- Thoras license key (email support@thoras.ai if you don’t have one)
- Recommended Kubernetes Minimum: 1.24+

## Upgrading

A major chart version change (like v1.2.3 -> v2.0.0) indicates that there is an incompatible breaking change needing manual actions.

Detailed upgrade procedures found [here](./UPGRADE.md).

### [To 5.x](./UPGRADE.md#to-5x)

- **Dashboard now requires authentication.** Fronted by an oauth2-proxy
  sidecar (`htpasswd` default, `oidc` optional).
  - If you currently ship an oauth2-proxy sidecar, see [migration docs](./UPGRADE.md#migrating-from-the-standalone-oauth2-proxy-sidecar).
  - If you provide external auth via ingress or gateway, see [externally-managed auth notes](./UPGRADE.md#externally-managed-auth).
- **Chart no longer seeds Secrets.** A new `thoras-config-controller`
  component owns seeding and rotation. Upgrades from 4.x migrate existing
  seeded Secrets automatically; see
  [In Cluster Secret Seeding and Update Monitoring](./UPGRADE.md#in-cluster-secret-seeding-and-update-monitoring).
- **`featureFlags.enableSimpleAuthSecret` renamed** to
  `apiClientSecret.enabled`. Legacy field still works as an alias; see
  [Feature flag deprecation](./UPGRADE.md#feature-flag-deprecation).

See [UPGRADE.md](./UPGRADE.md#to-5x) for step-by-step migration.

## Installing the Chart

### Use the Thoras Helm repo

Install the Thoras Helm repo, which will give you access to all of the
Thoras Helm charts.

```
helm repo add thoras https://thoras-ai.github.io/helm-charts
helm repo update thoras
```

### Install Thoras

1. Note the name of your license key file. We'll use `thoras_license.txt`
   in the example below.
2. Install Thoras via Helm:

```
helm install thoras thoras/thoras \
  --namespace thoras \
  --create-namespace \
  --set imageCredentials.password="$(cat ./thoras_license.txt)"
```

### Verify installation

Confirm all Thoras pods reach `Running` status (usually takes 1-2
minutes):

```
kubectl get pods -n thoras
```

On a fresh install the workload pods briefly report
`CreateContainerConfigError` while they wait for config-controller to
seed secrets. This resolves itself; no action is needed.

### Recovering from a failed install or upgrade

A failed `helm install` or `helm upgrade` can stop before Helm's
post-install and post-upgrade hooks run. The operator does not depend on
those hooks for its admission webhooks: it writes the CA from the
`thoras-tls-certs` secret into the `caBundle` of `pods.thoras.ai` and
`validation.thoras.ai` at startup and every 30 seconds. After the secret
changes, expect the webhooks to be fixed within about 2 minutes (kubelet
refreshes the mounted secret, then the next check runs).

1. Check the operator logs for what is wrong:

   ```
   kubectl logs -n thoras deploy/thoras-operator | grep -E "caBundle|CRDs are missing"
   ```

   - `Patched webhook caBundle`: the webhooks were repaired.
   - `Webhook caBundle is not valid`: the operator could not fix them. The
     error says why, for example a missing `ca` key in the secret or an RBAC
     denial.
   - `Thoras CRDs are missing`: lists the CRDs that do not exist. The
     operator waits for them before starting its controllers and shows as
     Running but not Ready while it waits. The webhooks are still repaired
     during the wait.

   A wrong CA or a missing CRD also fails the operator's readiness probe,
   so `kubectl get pods -n thoras` shows the operator as `0/1` Ready.

2. The same state is exported as metrics on the operator's metrics port:
   `thoras_operator_webhook_ca_bundle_valid{configuration,webhook}` and
   `thoras_operator_crd_installed{crd}`. Both are 1 when healthy. Alert on
   either being 0 for more than 5 minutes.

3. Run `helm upgrade --install` with the same release name, namespace,
   values and chart `--version` as the failed run. This restores missing
   CRDs and any other resources the failed run did not create. A failed
   `helm install` keeps its release, so repeating `helm install` fails with
   `cannot reuse a name that is still in use`.

Prefer cert-manager mode (`thorasOperator.webhookCertGen.certManager.enabled:
true`) when cert-manager is already in the cluster, and always for GitOps
deployments that do not run Helm hooks. cert-manager injects the CA
continuously; the operator then only checks the `caBundle` and reports it.

### Load the dashboard

Port-forward the dashboard Service to your workstation:

```
kubectl port-forward -n thoras svc/thoras-dashboard 8080:80
```

Then open <http://localhost:8080>. Sign in with:

- **Username**: `thoras` (`thorasDashboard.auth.htpasswd.username`)
- **Password**: seeded by config-controller into the
  `thoras-config-controller` Secret:

  ```
  kubectl get secret thoras-config-controller -n thoras \
    -o jsonpath='{.data.dashboard-auth-password}' | base64 -d
  ```

If you pinned the password in values or point at your own Secret via
`thorasDashboard.auth.htpasswd.existingSecret`, use that instead; the
lookup above only applies to the default seeded-by-controller path. See
[Secrets](#secrets) for the full resolution model.

## ArgoCD

Argo CD renders manifests without `lookup`, so a small set of chart
outputs still drifts on every reconcile. To prevent this, do the following:

- Set `featureFlags.enableLegacySecretSeeding: false` once
  `thoras-config-controller` carries the migrated keys (see
  [Legacy Secret Seeding](#legacy-secret-seeding) for more details).
- Tell Argo to ignore these fields in your `Application`'s
  `spec.ignoreDifferences`:

```yaml
ignoreDifferences:
  #  The webhook configs' `caBundle` is injected in-cluster after apply
  - group: admissionregistration.k8s.io
    kind: MutatingWebhookConfiguration
    jqPathExpressions:
      - ".webhooks[]?.clientConfig.caBundle"
  - group: admissionregistration.k8s.io
    kind: ValidatingWebhookConfiguration
    jqPathExpressions:
      - ".webhooks[]?.clientConfig.caBundle"
  # The `thoras-forecast-worker` replica count is managed by Thoras at runtime.
  - jsonPointers:
      - /spec/replicas
    kind: Deployment
    name: thoras-forecast-worker
  # Until featureFlags.enableLegacySecretSeeding is false, the pre-5.0 Secrets
  # render with fresh random values on every reconcile. Keep the live data.
  - jsonPointers:
      - /data
    kind: Secret
    name: api-client-secret
  - jsonPointers:
      - /data
    kind: Secret
    name: thoras-timescale-password
```

Ignoring a difference only changes what Argo compares. Add
`RespectIgnoreDifferences=true` to the Application's `spec.syncPolicy.syncOptions`
so a sync leaves those fields alone as well.

## helm template

The following should be done if you use a deployment strategy that uses `helm template`:

### Turn Legacy Secret Seeding Off After Migration

Set `featureFlags.enableLegacySecretSeeding: false` once `thoras-config-controller`
carries the migrated keys (see [Legacy Secret Seeding](#legacy-secret-seeding) for
more details). Until then, apply the rendered `api-client-secret` and
`thoras-timescale-password` only when they do not already exist: without `lookup`
the chart renders them with fresh random values, and overwriting the live ones
before config-controller has migrated them changes the credentials in use.

### Webhook certificates

If you have cert-manager, set `thorasOperator.webhookCertGen.certManager.enabled: true` when
rendering offline. The default certgen path emits a set of imperative
`Job`/`ClusterRole`/`ServiceAccount` resources gated on Helm lifecycle
hooks (`pre-install`, `pre-upgrade`), which GitOps tools handle poorly.
cert-manager mode replaces them with declarative `Issuer` and
`Certificate` CRs. Requires cert-manager installed in the cluster.

cert-manager also lets you turn on TLS for the bundled TimescaleDB (see
[Bundled TimescaleDB TLS](#bundled-timescaledb-tls)).

## Configuration

### Secrets

Almost every secret/credential is configured via the chart one of three ways, in this order of precedence:

1. An externally managed secret by setting `*.existingSecret.secretName` or `*SecretRefName` values
2. In plain text via the appropriate field in values.yaml (stored in the `thoras-helm-values` Secret)
3. Default: Thoras's config-controller service seeds secrets in cluster (stored in the `thoras-config-controller` Secret)

| Credential                 | Existing Secret                                                             | Values field                                 |
| -------------------------- | --------------------------------------------------------------------------- | -------------------------------------------- |
| API client token           | `apiClientSecret.existingSecret.{secretName,secretKey}`                     | `apiClientSecret.secret`                     |
| Dashboard password         | `thorasDashboard.auth.htpasswd.existingSecret.{secretName,passwordKey}`     | `thorasDashboard.auth.htpasswd.password`     |
| Dashboard cookie secret    | `thorasDashboard.auth.htpasswd.existingSecret.{secretName,cookieSecretKey}` | `thorasDashboard.auth.htpasswd.cookieSecret` |
| TimescaleDB DSN            | `externalTimescale.{secretRefName,secretRefKey}`                            | `externalTimescale.dsn`                      |
| TimescaleDB password       | — (bundled database only)                                                   | — (not configurable)                         |
| GPU database password, DSN | Not configurable (seeded with `gpu.enabled`)                                | Not configurable                             |
| Slack webhook              | `slackWebhookUrlSecretRef{Name,Key}`                                        | `slackWebhookUrl`                            |
| Cloud-sync cluster key     | `cloudSync.clusterKeySecretRef{Name,Key}`                                   | `cloudSync.clusterKey`                       |
| Cloud-sync join secret     | `cloudSync.joinSecretSecretRef{Name,Key}`                                   | `cloudSync.joinSecret`                       |
| MCP client token           | `thorasMcp.auth.existingSecret.{secretName,secretKey}`                      | `thorasMcp.auth.token`                       |
| Telemetry token            | `telemetry.existingSecret.{secretName,secretKey}`                           | `telemetry.token` (never generated)          |
| Dashboard OIDC credentials | `thorasDashboard.auth.oidc.existingSecret.*`                                | — (never chart-managed)                      |

### Registering a cluster automatically

Instead of creating each cluster through the console API and copying its key into
values, you can give every cluster the same join secret. A cluster uses it only to
register, and receives its own cluster key, which it sends data with from then on.
Rotating the join secret doesn't affect clusters that have already joined.

Joining is off on the console by default. The console chart's
[Joining by itself](../thoras-console/README.md#joining-by-itself) covers turning it on,
and [Allowing a rejoin](../thoras-console/README.md#allowing-a-rejoin) covers letting a
cluster join again.

Once it's on, read the join secret from the console install:

```bash
kubectl get secret thoras-console-config-controller -n thoras-console \
  -o jsonpath='{.data.cluster-join-secret}' | base64 -d
```

then set it on each agent install alongside a name and the console's ingest address:

```yaml
cluster:
  name: production-eu # required: the console registers the cluster under it
cloudSync:
  baseUrl: https://console-api.example.com
  joinSecret: <the secret>
```

The ingest address is `console-api`'s own host, not the dashboard's: the dashboard
refuses ingest. See the console chart's
[ingest address](../thoras-console/README.md#the-ingest-address).

config-controller then seeds a stable install ID, calls the console once, and writes the
cluster key it receives into `thoras-config-controller`. Until that succeeds the
workloads run with cloud sync off rather than failing, and they restart once it lands.
Re-running `helm upgrade` does not re-register: the key is preserved.

A pinned cluster key and a join secret are mutually exclusive. Setting both disables
cloud sync and prints a warning, rather than silently picking one.

### Rotating secrets

Config-controller watches every credential in the table above and, when one
changes, restarts the workloads that consume it. Restarts are performed by evicting
pods (never by patching the pod template), so they do not register as drift
in GitOps tools. No manual `kubectl rollout restart` is needed.

How you rotate depends on where the value lives:

- **Externally managed Secret**: update the value in your Secret. The
  controller picks up the change within roughly a minute and rolls the
  consumers.
- **Pinned in values**: change the value in `values.yaml` and run
  `helm upgrade` and the controller rolls the consumers.
- **Seeded by config-controller**: for the API client secret and the dashboard
  values, remove the key from `thoras-config-controller`; the controller seeds a
  new value and rolls the consumers. For the GPU database, remove
  `gpu-timescale-password` and `gpu-timescale-dsn` together; the GPU database
  sets the new password when it restarts. Do not remove the bundled database password
  key: set a new password on the database, then patch `timescale-password` and
  `timescale-dsn` together. See
  [UPGRADE.md](./UPGRADE.md#rotating-the-generated-credentials-after-upgrading).

Notes:

- Set `thorasConfigController.enableRestartRollouts: false` to have the
  controller log the rollouts it would perform without evicting anything.

### Legacy Secret Seeding

Config-controller seeds credentials directly into `thoras-config-controller`. By
default the chart still renders the pre-5.0 `api-client-secret` and
`thoras-timescale-password` Secrets as migration sources, so an upgrade from 4.x
keeps its credentials whatever renders the chart. Nothing consumes them.

Once `thoras-config-controller` carries the migrated keys, set
`featureFlags.enableLegacySecretSeeding: false`. On `helm upgrade` the chart then
renders them only while a migration is still pending; under Argo CD or
`helm template`, where the chart cannot see the cluster, it stops rendering them,
so confirm the keys first. The default flips in 6.0, when the templates are
removed. See
[UPGRADE.md](./UPGRADE.md#in-cluster-secret-seeding-and-update-monitoring).

### Keeping autoscalers from moving the bundled database

The `metrics-collector` pod runs the bundled TimescaleDB. When a node
autoscaler evicts it to consolidate a node, every Thoras component loses its
database connection until the pod is running again. Without
`metricsCollector.persistence.enabled`, the stored metrics are lost as well.
`metricsCollector.disruptionProtection` adds pod annotations that stop this. It
has no effect with an external TimescaleDB.

Cluster Autoscaler is covered by default. The chart sets
`cluster-autoscaler.kubernetes.io/safe-to-evict: "false"`, so Cluster Autoscaler
doesn't scale down the pod's node. Node group upgrades and `kubectl drain`
still move the pod.

Karpenter is opt-in. To turn it on, set:

```yaml
metricsCollector:
  disruptionProtection:
    karpenter: true
```

This sets `karpenter.sh/do-not-disrupt: "true"`, so Karpenter doesn't
consolidate the node. It has these trade-offs:

- Drift no longer moves the database, so its node stays on the old AMI until you replace the node by hand. Restarting the pod alone is not enough.
- Karpenter won't evict the pod when draining its node, so a spot interruption stops the database uncleanly. Use on-demand capacity through `metricsCollector.affinity`.
- A node past `expireAfter` stays up until the pod goes, and can use up the NodePool's disruption budget. Use a NodePool with `expireAfter: Never`, or set `terminationGracePeriod`, which also lets drift move the database.

Changing either setting restarts the database once. Without persistence, that
restart loses the stored metrics; see
[UPGRADE.md](./UPGRADE.md#stored-metrics-are-lost-unless-persistence-is-on).
`helm upgrade --reuse-values` keeps both settings off for a release installed
before they existed; use `--reset-then-reuse-values` to apply the defaults. A
key you set in `podAnnotations` or `metricsCollector.podAnnotations` overrides
the chart's value for it.

### Affinity Configuration

Define affinity rules globally or per-component. Components opt into global affinity by default and can add component-specific rules that merge with global settings.

```yaml
# Global affinity (applied to all components)
affinity:
  nodeAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      nodeSelectorTerms:
        - matchExpressions:
            - key: node-pool
              operator: In
              values:
                - thoras-pool

# Component-specific affinity (merged with global)
thorasOperator:
  affinity:
    podAntiAffinity:
      preferredDuringSchedulingIgnoredDuringExecution:
        - weight: 100
          podAffinityTerm:
            labelSelector:
              matchExpressions:
                - key: app
                  operator: In
                  values:
                    - high-priority-app
            topologyKey: kubernetes.io/hostname

# Opt out of global affinity
thorasApiServerV2:
  useGlobalAffinity: false
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: dedicated-pool
                operator: In
                values:
                  - api-pool
```

All components support `<component>.useGlobalAffinity` (default: `true`) and `<component>.affinity` fields.

**Note:** `metricsCollector` and `thorasForecast` ship optional built-in anti-affinity rules to avoid co-location. These are opt-in: `featureFlags.enableForecastCollectorAntiAffinity` (default `false`) keeps the collector and forecast worker on separate nodes; `thorasForecast.enableSelfAntiAffinity` (default `false`) spreads forecast-worker replicas. When enabled they merge with global/component settings.

### Example Thoras Monitor Configuration

`thorasMonitor.config` is raw monitor YAML. `general.metadata` holds optional string key/value pairs that are surfaced on every named monitor Slack alert, one line per pair. This is useful to disambiguate clusters that share a name across regions (e.g. `prod-a` in `use1` and `euw1`):

```yaml
# values.yaml
---
thorasMonitor:
  config: |
    general:
      name: 'prod-a'
      monitor_cadence: 5m
      metadata:
        region: euw1
    alerts:
      - name: thoras_deployments
        notification_cooldown: 15m
        enabled: true
      - name: no_suggestions
        notification_cooldown: 15m
        enabled: true
```

The alert is then prefixed with the metadata:

```
*Cluster:* prod-a
*region:* euw1
*Alert:* thoras_deployments
...
```

#### Deployment health alerting (`thoras_deployments`)

By default the `thoras_deployments` alert fires only when a Thoras deployment has zero available replicas (nothing serving). It does not alert on partial degradation or on individual failed pods while healthy replicas remain, and it stays quiet for deployments intentionally scaled to zero.

To be warned before a deployment is fully down, set an availability `threshold` (a ratio between 0 and 1) on the alert. It then fires while `availableReplicas / desiredReplicas` is below that fraction:

```yaml
# values.yaml
---
thorasMonitor:
  config: |
    general:
      name: 'prod-a'
    alerts:
      - name: thoras_deployments
        enabled: true
        options:
          # alert when fewer than half the desired replicas are available
          threshold: 0.5
```

### Thoras Dashboard

#### Thoras Dashboard Authentication

The dashboard ships with HTTP authentication enabled by default, terminated by
an [oauth2-proxy](https://oauth2-proxy.github.io/oauth2-proxy/) sidecar. Two
modes are supported via `thorasDashboard.auth.mode`: `htpasswd` (default,
chart-managed username + password) and `oidc` (full OIDC login flow against
your identity provider). Fields under the unused mode's block are silently
ignored, so switching between modes is just flipping `auth.mode`. Credentials
and session cookies are only meaningful behind TLS — terminate TLS at the edge.

##### Bring your own auth

Set `thorasDashboard.auth.enabled: false` to disable the built-in sidecar and
front the dashboard with your own auth — for example a custom SSO sidecar
wired through `extraContainers` and `service.targetPort`, an edge-level auth
plugin, or a service-mesh policy.

```yaml
thorasDashboard:
  auth:
    enabled: false
```

To limit which workloads can reach the dashboard port, see
`thorasDashboard.ingressSources` under [NetworkPolicy](#networkpolicy).

This leaves the dashboard reachable in-cluster with no auth in front of it,
which exposes part of the API it proxies to and subverts `apiClientSecret`.
Only safe if something external gates every request.

##### htpasswd mode

config-controller seeds a random password and cookie secret on first install.
Retrieve the password:

```bash
kubectl get secret thoras-config-controller -n <namespace> \
  -o jsonpath='{.data.dashboard-auth-password}' | base64 -d
```

##### OIDC mode

Register the dashboard as an OIDC application with your identity provider,
create a Kubernetes Secret with the resulting credentials, and switch the
chart into OIDC mode:

```yaml
thorasDashboard:
  auth:
    mode: oidc
    oidc:
      provider: oidc # oidc for Okta; entra-id for Microsoft Entra ID
      issuerURL: https://<your-okta-domain>/oauth2/default
      redirectURL: https://thoras.example.com/oauth2/callback
      emailDomains: [example.com]
      existingSecret:
        secretName: oauth2-proxy-secrets
```

The Secret must contain three keys (names configurable via
`auth.oidc.existingSecret.{clientIDKey,clientSecretKey,cookieSecretKey}`):

```bash
kubectl create secret generic oauth2-proxy-secrets -n <namespace> \
  --from-literal=client-id="<idp-client-id>" \
  --from-literal=client-secret="<idp-client-secret>" \
  --from-literal=cookie-secret="$(openssl rand -base64 32 | head -c 32 | base64)"
```

The `redirectURL` must exactly match the redirect URI registered on the IdP
application.

**NOTE:** `thorasDashboard.auth.cookieSecure` defaults to `false` so `kubectl
  port-forward` works (Safari drops Secure cookies over plain HTTP).
Set it to `true` in production; it requires TLS at the edge.

**NOTE:** `thorasDashboard.auth.cookieSameSite` defaults to `lax`, which stops
  browsers sending the session cookie on cross-site POSTs (CSRF) while keeping
  the OIDC callback working. Avoid `strict`: the callback is a cross-site
  top-level navigation, so sign-in can fail. `none` requires `cookieSecure: true`.

##### Actor attribution and audit events

When `thorasDashboard.auth.enabled` (the default), nginx forwards the
oauth2-proxy sidecar's identity headers (`X-Forwarded-Email`,
`X-Forwarded-User`) to the api-server, which records them as the actor on
audit events for privileged actions: scale-mode changes, pausing or resuming
scaling, and enrollment. In `htpasswd` mode every action is attributed to the
single shared username, so use `oidc` mode where per-person attribution
matters. With `auth.enabled: false` these headers are stripped before nginx
proxies the request, and actions are recorded with actor `unknown`.

This chart version is what makes that strip happen. On an older chart, or
on any chart with `auth.enabled: false`, nginx passes an unrecognized
request header through unchanged, so a browser talking to the dashboard
could set `X-Forwarded-Email` itself. Pair this with a `thorasVersion` that
records audit events (see the platform release notes for the version that
added it) — this chart change by itself has no effect, since it's the
api-server that reads and records the header. Also don't set
`--pass-user-headers=false` or `--skip-auth-strip-headers=true` under
`thorasDashboard.auth.extraArgs`; either one reopens the same gap even on
this chart version.

#### Example Thoras Dashboard Ingress Configuration

```yaml
# values.yaml
---
thorasDashboard:
  ingress:
    enabled: true
    ingressClassName: nginx
    annotations:
      cert-manager.io/cluster-issuer: letsencrypt-prod
      nginx.ingress.kubernetes.io/force-ssl-redirect: "true"
    hosts:
      - host: thoras.example.com
        paths:
          - path: /
            pathType: Prefix
    tls:
      - secretName: thoras-tls
        hosts:
          - thoras.example.com
```

Default `thorasDashboard.ingress.hosts` value:

```yaml
hosts:
  - host: thoras.local
    paths:
      - path: /
        pathType: Prefix
```

#### Example Thoras Dashboard Gateway API Configuration

Requires the Gateway API v1 CRDs (`gateway.networking.k8s.io/v1`) installed in
the cluster and an existing `Gateway` resource that the `parentRefs` below
target.

```yaml
# values.yaml
---
thorasDashboard:
  gatewayAPI:
    enabled: true
    annotations:
      example.com/annotation: value
    parentRefs:
      - name: my-gateway
        namespace: gateway-system
    hostnames:
      - thoras.example.com
    path: /
    pathType: PathPrefix
```

The rendered `HTTPRoute`'s `backendRefs.port` is derived from
`thorasDashboard.port` (default `80`), so changing the dashboard service port
automatically updates the route.

Default `thorasDashboard.gatewayAPI.parentRefs` value:

```yaml
parentRefs:
  - name: gateway
    namespace: default
```

Default `thorasDashboard.gatewayAPI.hostnames` value:

```yaml
hostnames:
  - thoras.local
```

### Thoras MCP Server

The MCP server lets MCP clients, such as AI assistants, work with Thoras: list
scale targets and their suggestions, and check utilization and costs. In
`read-write` mode they can also switch scale modes, pause scaling and enroll
workloads. It serves Streamable HTTP at `/mcp` on the `thoras-mcp` Service and
calls the Thoras API server inside the cluster. It is off by default.

```yaml
# values.yaml
thorasMcp:
  enabled: true
  # read-only (default), or read-write to also allow changes
  mode: read-only
```

When turning it on for an existing release, upgrade with
`--reset-then-reuse-values` rather than `--reuse-values`, so the new
`thorasMcp` defaults are applied.

Clients authenticate with a bearer token, which config-controller generates
unless you set `thorasMcp.auth.token` or `thorasMcp.auth.existingSecret` (see
[Secrets](#secrets)). Read the generated one with:

```bash
kubectl get secret thoras-config-controller -n thoras \
  -o jsonpath='{.data.mcp-auth-token}' | base64 -d
```

To try it from your machine, port-forward the Service and point your MCP
client at `http://localhost:8080/mcp` with the header
`Authorization: Bearer <token>`. The server has no OAuth flow, so the client
must send the header itself.

```bash
kubectl port-forward svc/thoras-mcp -n thoras 8080:80
```

To reach it from outside the cluster, put your own Ingress or Gateway in front
of the Service. With `networkPolicy.enabled`, the server port accepts traffic
from any source; narrow it with `thorasMcp.extraIngressRules`.

### Telemetry

Telemetry sends Thoras health data, such as heartbeats, alert events and
startup snapshots, to Thoras. It is off by default: with
`telemetry.enabled: false` the chart deploys nothing for it and nothing is
sent. Leave it off on air-gapped installs.

When on, the chart runs one Fluent Bit pod, `thoras-telemetry`, which forwards
records posted to its Service over HTTPS to the Thoras ingest gateway. The
worker, GPU worker, api-server and operator get the forwarder's URL in
`SERVICE_TELEMETRY_URL` and send their alerts and error events to it, once
their release supports telemetry. It needs no host access, no extra privileges and no
Kubernetes API access, and it does not tail node logs.

```yaml
# values.yaml
telemetry:
  enabled: true
  endpoint: https://<gateway host>
  # The token Thoras issued for this cluster, or use telemetry.existingSecret
  token: <token>
```

If the gateway is unreachable or answers 5xx, the forwarder keeps records in a
disk buffer (`telemetry.bufferSizeMB`) and retries with backoff. A 4xx other
than 408 or 429, such as a revoked token, drops that batch without retrying. A
429 pauses delivery for as long as the gateway's Retry-After asks. Once the buffer is full it drops the
oldest records. It also drops records arriving faster than about 50 a second,
which keeps each request well under the gateway's 5000-record limit. Thoras
itself is never affected.

Gateway traffic uses `proxy.httpsProxy` (or `proxy.httpProxy`) unless
`telemetry.proxy` is set. A proxy URL with credentials must be `https://`, and
`telemetry.logLevel`, and any `FLB_LOG_LEVEL` in the global `env`, must stay at
`info` or lower, because Fluent Bit logs the credentials at `debug` and
`trace`. An `FLB_LOG_LEVEL` set with `valueFrom` can't be checked, so it isn't
accepted alongside proxy credentials. The Fluent Bit image comes from `cr.fluentbit.io`;
mirror it and set `telemetry.image.repository` if your nodes can't reach it.
With `networkPolicy.enabled`, the forwarder accepts traffic only from its own
namespace and reaches only DNS and the gateway (or proxy) port; see
`telemetry.egressCidrs`. With the `cilium` flavor, an in-cluster proxy needs a
rule in `telemetry.extraEgressRules`, because the policy matches the proxy's
host name, which doesn't cover in-cluster endpoints. Telemetry can't be turned
on with `fips.enabled`, because the Fluent Bit image is not a FIPS build.

When turning it on for an existing release, upgrade with
`--reset-then-reuse-values` rather than `--reuse-values`, so the new
`telemetry` defaults are applied.

### FIPS mode

`fips.enabled: true` runs FIPS variants of the images. Every Thoras image tag
gets a `-fips` suffix: `thorasVersion` `4.125.0` pulls `services:4.125.0-fips`,
and a per-component `imageTag` override such as `4.125.1` becomes
`4.125.1-fips`. A tag that already ends in `-fips` is used as is. A tag with
a digest (`4.125.0@sha256:...`) fails the render: a digest can't take the
suffix and may point at a non-FIPS image. The oauth2-proxy sidecar uses
`thorasDashboard.auth.fipsImageTag`. Go containers (the `services` binaries
and oauth2-proxy) get `GODEBUG=fips140=on`. Don't override it with
`fips140=only`: oauth2-proxy does not start in that mode. A `GODEBUG` set in
`env` is rendered after the chart's, so the container gets both entries and
Kubernetes uses yours.

`-fips` images exist from the first release that includes
thoras-ai/platform#5458 and #5460. `thorasVersion`, and any per-component
`imageTag`, must be that release or newer. With an older version, the
`-fips` tag doesn't exist, so the pre-install hook Job fails to pull its
image and the install fails.

FIPS installs need:

- An external database. The bundled TimescaleDB has no FIPS build, so set
  `externalTimescale` and run the database on your own FIPS platform. The DSN
  must set `sslmode=verify-full` exactly once, written as an unquoted
  parameter with no spaces around `=`: `?sslmode=verify-full` or
  `&sslmode=verify-full` in a URL, or `sslmode=verify-full` in a key/value
  DSN. The chart checks an inline `externalTimescale.dsn` when it is the DSN
  in use; with `secretRefName` set, the Secret's DSN is used instead, and it
  can't be checked at render time, so make sure it follows the same form. The
  database password must be at least 14 bytes: FIPS mode rejects shorter HMAC
  keys, and SCRAM uses the password as one.
- No htpasswd dashboard sign-in, which checks a bcrypt hash that is not FIPS
  approved. Use OIDC (`thorasDashboard.auth.mode: oidc`), turn dashboard auth
  off (`thorasDashboard.auth.enabled: false`) and put your own in front, or
  turn the dashboard off (`thorasDashboard.enabled: false`).
- cert-manager for the webhook certificates
  (`thorasOperator.webhookCertGen.certManager.enabled: true`). The
  kube-webhook-certgen Jobs are not used.

The render fails if any of these is missing. With these settings no
third-party image except oauth2-proxy runs: no TimescaleDB, `alpine`, `httpd`
or `kube-webhook-certgen`.

```yaml
fips:
  enabled: true
externalTimescale:
  secretRefName: thoras-timescale-dsn
  secretRefKey: dsn # postgres://...?sslmode=verify-full
thorasOperator:
  webhookCertGen:
    certManager:
      enabled: true
thorasDashboard:
  auth:
    mode: oidc
    oidc:
      issuerURL: https://idp.example.com
      redirectURL: https://thoras.example.com/oauth2/callback
      existingSecret:
        secretName: oauth2-proxy-secrets
```

FIPS mode on the nodes (kernel and OS) is configured on your side; the images
carry their own validated modules either way.

### NetworkPolicy

Set `networkPolicy.enabled: true` to render per-component policies.
`networkPolicy.flavor: kubernetes` (default) emits standard
`networking.k8s.io/v1` `NetworkPolicy` for any NetworkPolicy-capable
CNI; `cilium` emits `CiliumNetworkPolicy` (`cilium.io/v2`) and requires
[Cilium](https://cilium.io/). Any other value fails the render rather than
quietly producing no policy; the names are lower-case.

`networkPolicy.apiServerPorts` (default `[443, 6443]`) must list the
port the API server actually listens on post-DNAT — set it to `8443`
on minikube, etc. The `cilium` flavor ignores this key and targets the
API server by identity.

Each component block accepts `extraIngressRules` / `extraEgressRules`,
appended verbatim to both flavors. When dashboard OIDC auth is
enabled, the chart opens broad egress on port `443` so oauth2-proxy
can reach the IdP; tighten with a layered `CiliumNetworkPolicy` scoped
by `toFQDNs`, or manage egress out-of-band.

`thorasDashboard.ingressSources` limits which sources can reach the dashboard
port. Each entry uses the syntax of `networkPolicy.flavor`. Once set, only the
listed sources are allowed, including from the release namespace, so include
whatever fronts the dashboard:

```yaml
networkPolicy:
  enabled: true
thorasDashboard:
  ingressSources:
    # networkPolicy.flavor: kubernetes
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: ingress-nginx
      podSelector:
        matchLabels:
          app.kubernetes.io/name: ingress-nginx
```

```yaml
networkPolicy:
  enabled: true
  flavor: cilium
thorasDashboard:
  ingressSources:
    - fromEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: ingress-nginx
            app.kubernetes.io/name: ingress-nginx
```

With a `NodePort` or `LoadBalancer` Service, traffic can arrive from node
addresses, so allow those or set `externalTrafficPolicy: Local` where it
preserves the client address. The sources apply to `service.targetPort` when it
is set, and to `containerPort` otherwise. `thorasDashboard.extraIngressRules` is
still appended to the policy. The policy only takes effect on a CNI that enforces
it. Setting `ingressSources` without `networkPolicy.enabled` fails the render.

With cost collection or cloud sync on, the worker can reach AWS Cost Explorer
and the console on port `443`, limited to `thorasWorker.httpsEgressCidrs`. Add
`::/0` for an IPv6 console or dual-stack AWS endpoints. The `kubernetes` flavor's
`apiServerPorts` allow their ports to any address, `443` by default, so narrowing
there also means taking `443` out of that list. A per-cluster cost collector or
CUR ingestion can also reach the EKS Pod Identity agent at `169.254.170.23:80`. A
console on another port needs `extraEgressRules`.

### Operator on the host network

The operator serves Thoras's admission webhooks. The Kubernetes API server calls
them through the `thoras-webhooks` Service, so it must be able to reach the
operator pods. On EKS with an overlay CNI (Calico VXLAN, Cilium overlay)
instead of the VPC CNI, the control plane reaches node IPs but not pod IPs. The
webhooks then time out and fail open: Thoras stops adjusting pods at admission.

Set `thorasOperator.hostNetwork.enabled: true` to run the operator in each
node's network namespace, so the webhooks are served on node IPs:

```yaml
thorasOperator:
  hostNetwork:
    enabled: true
```

What changes:

- The operator binds `9443` (webhooks), `8081` (probes) and
  `thorasOperator.prometheus.port` (default `9101`) on its node. These count
  as host ports, so each node runs at most one replica and
  `thorasOperator.replicas` must not exceed the nodes the operator can
  schedule on. Nothing else on those nodes may use the ports. Only the metrics
  port is configurable.
- Rollouts replace one replica at a time (`maxSurge: 0`) instead of surging.
- `dnsPolicy` is `ClusterFirstWithHostNet`, so cluster Service names still
  resolve. Override it with `thorasOperator.hostNetwork.dnsPolicy` only with a
  policy that still resolves them: without cluster DNS the operator can't
  resolve TimescaleDB, never becomes ready, and the rollout stalls.
- The security trade-off: the operator sees the node's interfaces and can
  reach anything the node can. Pod NetworkPolicies no longer apply to it, so
  the chart's operator policy and `thorasOperator.extraIngressRules` /
  `extraEgressRules` have no effect. Its ports listen on every node interface,
  so the metrics endpoint (and pprof, if `thorasOperator.pprof.enabled`; leave
  it off) is reachable by anything that can reach the node. It still runs as a
  non-root user with every capability dropped. The Pod Security `baseline` and
  `restricted` levels refuse host networking, so the release namespace needs
  the `privileged` level.
- The operator's connections to other pods come from node or tunnel
  addresses. With `featureFlags.enablePrometheusMetricScraping`, it scrapes
  workload pods directly, so policies that admit the operator by pod or
  namespace selector must admit those addresses instead.
- The control plane must be allowed to reach the nodes on `9443`. Nodes that
  carry the EKS cluster security group (managed node groups by default)
  already allow it; a node security group of your own must allow inbound TCP
  `9443` from the cluster security group.

With `networkPolicy.enabled`, the collector's policy must admit the operator's
TimescaleDB traffic, which now comes from node addresses rather than a pod. The
`cilium` flavor admits the `host` and `remote-node` entities on the TimescaleDB
port; use it on a Cilium CNI, where CIDR rules don't match node addresses.
The `kubernetes` flavor admits `thorasOperator.hostNetwork.sourceCIDRs` on that
port, and fails the render if the list is empty:

```yaml
networkPolicy:
  enabled: true
thorasOperator:
  hostNetwork:
    enabled: true
    sourceCIDRs:
      - 10.0.0.0/16        # node subnets
      - 192.168.0.0/16     # Calico IP pool CIDR (tunnel addresses)
```

On overlay CNIs, traffic from a host-network pod to a pod on another node
leaves through the tunnel, with the sending node's tunnel address as its source,
not its node IP. Each node takes its tunnel address from the CNI's IP pool, so
on Calico VXLAN list the IP pool CIDR (`kubectl get ippools -o yaml`). It keeps
working as nodes are added and replaced, for example by Karpenter. The
trade-off is that every pod in the cluster can then reach the TimescaleDB port,
which still requires the database credentials.

For a fixed set of nodes, each node's tunnel address as a `/32` is narrower,
but the list breaks on the next new node:

```bash
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.annotations.projectcalico\.org/IPv4VXLANTunnelAddr}{"\n"}{end}'
```

### GPU data collection

Set `gpu.enabled: true` to run `thoras-gpu-worker`, a separate Deployment of
the worker image that runs only GPU collection. It records GPU node, pod,
Karpenter NodeClaim and NodePool, and event data from the Kubernetes API, plus
DCGM exporter and Triton series from Prometheus, into the GPU database,
`thoras-gpu-database`, a TimescaleDB of its own rather than the Thoras
database. The main worker never runs GPU collection. Rows older than
`gpu.retention` are deleted by the GPU worker.

To collect GPU data without changing a thoras release, install the
[thoras-gpu-collector](../thoras-gpu-collector/README.md) chart instead. It
runs the same collector and database, takes the same `gpu` values, and serves
the GPU export from the GPU worker.

```yaml
gpu:
  enabled: true
  prometheus:
    url: http://prometheus-server.monitoring.svc:9090
```

The GPU worker never writes to the Kubernetes API. Its own ServiceAccount is
bound to a ClusterRole with only `get`, `list` and `watch` on core `nodes`,
`pods` and `events`, and `karpenter.sh` `nodeclaims` and `nodepools`. The role
is cluster-wide even with `rbac.namespaces`, since GPU nodes are
cluster-scoped and GPU pods can run in any namespace.

With `gpu.prometheus.url` empty, the DCGM and Triton collectors are skipped and
Kubernetes data is still collected. With `networkPolicy.enabled`, the GPU
worker's policy allows egress to the URL's port (its explicit port, else `443`
for `https` and `80` for `http`) at any address, since a policy can't match a
hostname. Add narrower or extra rules with `gpu.worker.extraEgressRules`.

#### The GPU database

GPU data never goes to the Thoras database, so a full GPU store can't fill
the disk the other components depend on, and installs without `gpu.enabled`
get no GPU tables. `thoras-gpu-database` is a single-replica Deployment
(`Recreate`) of the same TimescaleDB image, tag, pull policy and security
context as the bundled metrics-collector database, so an install that runs the
bundled database has no new image to approve; one on `externalTimescale` pulls
that image for the first time. It stores its data on a PVC,
`thoras-gpu-database-data`, never an `emptyDir`, and is reached through the
`thoras-gpu-database` Service on port `5432`.
It runs as its own `thoras-gpu-database` ServiceAccount, which only carries
the registry pull secret (`imageCredentials.secretRef`, else
`thoras-secret-registry`): it has no RBAC and the pod mounts no token.

The PVC uses `gpu.database.persistence.storageClassName`, else
`metricsCollector.persistence.storageClassName`, else the cluster's default
StorageClass. A default install runs the bundled database on an `emptyDir`, so
the GPU database may be the chart's first PVC: on a cluster with no default
StorageClass, set one of these, or the PVC and the GPU database stay
`Pending`.

- **Credentials.** config-controller seeds its password and DSN into the
  `thoras-config-controller` Secret, as `gpu-timescale-password` and
  `gpu-timescale-dsn`, so `gpu.enabled` requires
  `thorasConfigController.enabled`. The GPU database sets the seeded password
  on every start. The GPU worker and the api-server read the DSN; the GPU
  worker never reads the Thoras database's credentials. To rotate, remove
  both keys from `thoras-config-controller` together.
- **Migrations.** The GPU worker migrates the GPU database on start from
  `./db/migrations-gpu` in the worker image (`SERVICE_MIGRATIONS_DIR`). The
  api-server reads GPU data for diagnostics bundles through
  `SERVICE_GPU_POSTGRESQL_DSN`, set only with `gpu.enabled`.
- **Connection pool.** The GPU worker's pool is `gpu.worker.postgresqlMaxConns`
  (default `4`), rather than the main worker's
  `thorasWorker.postgresql.maxConns` or `postgresql.maxConns`.
- **NetworkPolicy.** With `networkPolicy.enabled`, the GPU database admits only
  the GPU worker and the api-server, on `5432`, in both flavors.
- **TLS.** With `metricsCollector.timescale.tls.enabled`, the GPU database
  serves the bundled database's server certificate, which then also carries
  the `thoras-gpu-database` Service's names, and its clients connect with the
  same `sslmode`. When `gpu.enabled` is first turned on with TLS already on,
  the GPU worker fails `verify-full` and restarts for a minute or two, until
  cert-manager reissues the certificate with the new names and the GPU
  database reloads it. With `externalTimescale` the setting has no effect, as
  for the bundled database, so the GPU database runs without TLS.
- **Other bundled-database settings.** `metricsCollector.disruptionProtection`
  applies to it too. `metricsCollector.timescale.config` and `walRecovery` do
  not. With `externalTimescale`, the GPU database still runs in the cluster;
  there is no external GPU database option. `fips.enabled` fails the render,
  since the TimescaleDB image has no FIPS build.
- **Turning it off.** Setting `gpu.enabled` back to `false` deletes the GPU
  worker and GPU database Deployments but keeps the PVC,
  `thoras-gpu-database-data`, and all GPU data on it
  (`helm.sh/resource-policy: keep`, and for Argo CD
  `argocd.argoproj.io/sync-options: Prune=false,Delete=false`), as does
  `helm uninstall` or deleting the Argo CD Application. The Thoras
  database is untouched either way. Turning `gpu.enabled` back on in the same
  release and namespace reuses the kept volume and its data; the GPU database
  sets the current seeded password on start. To remove the preview
  completely, delete the PVC after turning it off or uninstalling:
  `kubectl delete pvc thoras-gpu-database-data -n <namespace>`.

#### Sizing the database

At the default `gpu.collectionInterval` of `5m`, GPU collection stores about:

- 7 DCGM fields x 288 samples, about 2,000 rows, per GPU per day
- 288 rows per Triton series per day

so 1,000 GPUs come to about 2 million DCGM rows a day, kept for
`gpu.retention` (60 days by default). `gpu.maxStorageMB` (default `2048`) caps
the GPU tables: above it the GPU worker pauses sampling and event and
inventory writes, keeps running and records the pause, and resumes once
retention or compression brings the tables back under.

The GPU database's PVC is sized from the cap unless
`gpu.database.persistence.size` is set: `gpu.maxStorageMB` plus 50%, rounded
up to whole Gi, so 3Gi at the default. The headroom is sized for WAL, which
the chart limits with `max_wal_size=256MB` (a soft limit postgres can exceed
under load), and compression work once the tables reach the cap. An explicit
size below `gpu.maxStorageMB` plus 25% fails the render, as does `gpu.maxStorageMB: 0`, which would leave
the disk with no cap. Kubernetes grows a PVC only when its StorageClass allows
expansion and never shrinks one, so before lowering `gpu.maxStorageMB` on an
install with a derived size, set `gpu.database.persistence.size` to the
current size.

The GPU worker needs a worker image from a platform release with the GPU
collector. The chart passes `--gpu-collector-only` as a container argument as
well as through `SERVICE_GPU_COLLECTOR_ONLY`. An older worker image rejects the
unknown flag and exits before starting (with status 0, so the pod shows
`Completed` and then `CrashLoopBackOff`) instead of running as a second full
worker.

#### Sizing the GPU worker

The GPU worker watches every pod in the cluster, not only GPU pods, because
GPU pods can run in any namespace. It lists every pod at startup and on each
relist, so memory peaks then, well above steady state. The default limit of
`2Gi` (request `512Mi`) is sized for a cluster of about 30,000 pods; that
peak has not been measured at that scale, so watch the worker's memory after
install. Raise `gpu.worker.resources.limits.memory` on larger clusters, or if
the worker is `OOMKilled` at startup.

### Extra objects

`extraObjects` deploys arbitrary manifests alongside Thoras, e.g. an
`ExternalSecret` for the license key or a `PodMonitor`. Entries are
rendered through `tpl`, so they can reference release values:

```yaml
extraObjects:
  - apiVersion: v1
    kind: ConfigMap
    metadata:
      name: "{{ .Release.Name }}-extra"
    data:
      cluster: "{{ .Values.cluster.name }}"
```

## Values

### Global

| Key                                          | Type    | Default                                          | Description                                                                                                                                                                                                                                                                                                                                                     |
| -------------------------------------------- | ------- | ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| thorasVersion                                | String  | 4.144.0                                          | Thoras app version                                                                                                                                                                                                                                                                                                                                              |
| imageCredentials.registry                    | String  | us-east4-docker.pkg.dev/thoras-registry/platform | Container registry name                                                                                                                                                                                                                                                                                                                                         |
| imageCredentials.username                    | String  | \_json_key_base64                                | Container registry username                                                                                                                                                                                                                                                                                                                                     |
| imageCredentials.password                    | String  | ""                                               | Container registry auth string                                                                                                                                                                                                                                                                                                                                  |
| resourceQuota.enabled                        | Bool    | false                                            | Enables resource quotas within Thoras                                                                                                                                                                                                                                                                                                                           |
| resourceQuota.pods                           | Number  | 200                                              | Maximum number of pods allowed                                                                                                                                                                                                                                                                                                                                  |
| resourceQuota.cronjobs                       | Number  | 200                                              | Maximum number of cronjobs allowed                                                                                                                                                                                                                                                                                                                              |
| resourceQuota.jobs                           | Number  | 200                                              | Maximum number of jobs allowed                                                                                                                                                                                                                                                                                                                                  |
| logLevel                                     | String  | info                                             | Default log level                                                                                                                                                                                                                                                                                                                                               |
| env                                          | list    | []                                               | Additional environment variables that will be passed onto all Thoras components                                                                                                                                                                                                                                                                                 |
| extraObjects                                 | list    | []                                               | Extra Kubernetes manifests deployed with the release. Entries may be objects or strings and are rendered through `tpl`. See [Extra objects](#extra-objects).                                                                                                                                                                                                    |
| slackWebhookUrl                              | String  | ""                                               | Slack Webhook URL destination for notifications.                                                                                                                                                                                                                                                                                                                |
| slackErrorsEnabled                           | Boolean | false                                            | Determines if error-level logs are sent to `slackWebHookUrl`                                                                                                                                                                                                                                                                                                    |
| cloudSync.clusterKeyID                       | String  | ""                                               | Identity of cluster sync key. Cloud sync is disabled if not specified                                                                                                                                                                                                                                                                                           |
| cloudSync.clusterKey                         | String  | ""                                               | Unique key identifying this cluster to the cloud.                                                                                                                                                                                                                                                                                                               |
| cloudSync.baseUrl                            | String  | "https://console.thoras.ai"                      | Console base URL. A self-hosted install **must** override this; the default points at Thoras' hosted console and nothing can detect a wrong value.                                                                                                                                                                                                              |
| cloudSync.joinSecret                         | String  | ""                                               | Register this cluster with the console instead of pinning a key. Requires `cluster.name`. Setting it alongside a cluster key disables cloud sync.                                                                                                                                                                                                               |
| cloudSync.joinSecretSecretRefName            | String  | ""                                               | Read the join secret from a Secret you manage. Both this and the key field are required.                                                                                                                                                                                                                                                                        |
| cloudSync.joinSecretSecretRefKey             | String  | ""                                               | Data key holding the join secret.                                                                                                                                                                                                                                                                                                                               |
| thorasConfigController.enableClusterAutoJoin | Bool    | null                                             | Unset derives auto-join from `cloudSync.joinSecret`. Set `false` to stop the outbound call without removing the secret.                                                                                                                                                                                                                                         |
| queriesPerSecond                             | String  | "50"                                             | Sets a maximum threshold for K8s API qps                                                                                                                                                                                                                                                                                                                        |
| nodeSelector                                 | Object  | {}                                               | Node selectors to designate specific nodes to run Thoras workloads                                                                                                                                                                                                                                                                                              |
| tolerations                                  | Array   | []                                               | Node taint tolerations to be used for to set up Thoras workloads                                                                                                                                                                                                                                                                                                |
| affinity                                     | Object  | {}                                               | Global affinity rules applied to all components (components opt-in by default via useGlobalAffinity)                                                                                                                                                                                                                                                            |
| rbac.namespaces                              | Array   | []                                               | List of namespaces used to scope Roles+Bindings for the Thoras apps. If undefined, ClusterRoles will be used instead                                                                                                                                                                                                                                            |
| costRefreshBatching.enabled                  | Boolean | true                                             | Enables refreshing cost data in concurrent batches                                                                                                                                                                                                                                                                                                              |
| costRefreshBatching.batchSize                | Number  | 200                                              | Number of AST costs to refresh per batch                                                                                                                                                                                                                                                                                                                        |
| costRefreshBatching.maxConcurrency           | Number  | 5                                                | Number of concurrent AST cost refresh batches to process concurrently                                                                                                                                                                                                                                                                                           |
| apiClientSecret.enabled                      | Boolean | true                                             | If true, components authenticate to the API server with a shared bearer token                                                                                                                                                                                                                                                                                   |
| apiClientSecret.secret                       | String  | ""                                               | Shared secret components send to the API server when `apiClientSecret.enabled` is true. Seeded by config-controller if empty. Setting a value overrides any existing value on the next `helm upgrade`. Config-controller rolls consumer workloads automatically (see [rotating secrets](#rotating-secrets)). `apiClientSecret.existingSecret` takes precedence. |
| apiClientSecret.existingSecret.secretName    | String  | ""                                               | Read the API-client secret from this pre-existing externally managed secret. Required key documented below                                                                                                                                                                                                                                                      |
| apiClientSecret.existingSecret.secretKey     | String  | api-client-secret                                | Key in `apiClientSecret.existingSecret.secretName` that holds the value.                                                                                                                                                                                                                                                                                        |

### Feature Flags

The following flags are considered temporary and gate access to specific behaviors that still undergoing testing before general availability.

| Key                                            | Type    | Default | Description                                                                                                                                                                                                                                                                                                                                                                    |
| ---------------------------------------------- | ------- | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| featureFlags.enableLegacySecretSeeding         | Boolean | true    | If true (the default through 5.x), always render the pre-5.0 `api-client-secret` and `thoras-timescale-password` Secrets as migration sources. If false, they render only while a live one is waiting to be migrated, which only `helm upgrade` can detect. Removed in 6.0. See [Legacy Secret Seeding](#legacy-secret-seeding)                                                                                                                |
| featureFlags.enableNodeDetailsCollector        | Boolean | true    | Collection of node detail snapshots                                                                                                                                                                                                                                                                                                                                            |
| featureFlags.enableAutoscalerEventCollector    | Boolean | true    | If true, the worker stores Karpenter and Cluster Autoscaler events for node pool insights. Grants the worker cluster-wide read access to Events. When upgrading an existing release, use `--reset-then-reuse-values` rather than `--reuse-values` so this default is applied                                                                                                   |
| featureFlags.enableEphemeralStorageCollector   | Boolean | false   | If true, the worker reads per-container ephemeral-storage usage from each node's kubelet (`/stats/summary` on port 10250) into metric snapshots. Grants the worker cluster-wide `get` on `nodes/stats` and, with `networkPolicy.enabled`, egress to port 10250. Off grants neither |
| featureFlags.enablePgLargeObjectStorage        | Boolean | true    | If true, enables storing blobs as postgres large objects                                                                                                                                                                                                                                                                                                                       |
| featureFlags.enableInformersStripManagedFields | Boolean | true    | If true, enables informer memory optimizations                                                                                                                                                                                                                                                                                                                                 |
| featureFlags.enableTypedInformers              | Boolean | true    | If true, enables additional informer memory optimizations                                                                                                                                                                                                                                                                                                                      |
| featureFlags.enableAstRecordMirroring          | Boolean | true    | If true, ASTs are mirrored to the database component                                                                                                                                                                                                                                                                                                                           |
| featureFlags.enablePodLogStreaming             | Boolean | false   | If true, the API server streams container logs and the dashboard shows pod logs                                                                                                                                                                                                                                                                                                |
| featureFlags.enableAutonomousReadiness         | Boolean | false   | If true, the dashboard shows the vertical autonomous readiness tab                                                                                                                                                                                                                                                                                                             |
| featureFlags.enableIdleSpend                   | Boolean | false   | If true, the dashboard shows the idle spend card on the cost tab                                                                                                                                                                                                                                                                                                               |
| featureFlags.enableModelGroups                 | Boolean | false   | If true, enables the grouped forecast engine for ASTs that set `model.group`. Each AST still forecasts from its own metrics. Lowers the default `thorasForecast.minLookbackToScale` to 1h for those ASTs                                                                                                                                                                       |
| featureFlags.enableGrouping                    | Boolean | false   | If true, turns on CI and run-to-completion workload sizing (preview) in the operator, worker and API server: the operator applies ClusterAIScaleGrouping rules (labels matching bare and Job pods, creates one AIScaleTarget per group), label-based AIScaleTargets over bare and Job pods report spec requests from the pods, and get OOM remediation                         |
| featureFlags.enableCpuStartupBoost             | Boolean | false   | Preview. If true, sets `SERVICE_CPU_STARTUP_BOOST_ENABLED` on the operator and worker for CPU startup boost (`vertical.startup_boost`), grants the operator `patch` on pods to write the `thoras.ai/startup-boost` marker (removed when a boost ends, added before a starting pod is boosted in place), and installs the `thoras-operator-startup-boost-marker` ValidatingAdmissionPolicy, which refuses any other change in those patches. A second copy, `thoras-operator-startup-boost-marker-hook`, is a pre-install and pre-upgrade hook, so the fence is in place before the grant; Helm keeps it when the flag is turned off or the chart is uninstalled. Needs Kubernetes 1.33 or newer |
| featureFlags.enableCostAlerts                  | Boolean | false   | If true, the worker checks cost alert rules hourly and posts to `slackWebhookUrl` when a day, week or month's cost goes above a rule's threshold, and the dashboard shows an Alerts tab for managing the rules. Rules on estimated cost work on any install. Rules on billed cost need the `billed_cost` dashboard extra: on the whole cluster they also need `thorasWorker.enableCostAndUsageCollector`, and with a scope they read the `thorasWorker.enableCurIngestion` report once it has found the cluster's pods, and need the collector only until then |
| featureFlags.enableGpuPoolsPreview             | Boolean | false   | Preview. With gpu.enabled, the dashboard shows GPU Pools: GPU NodePools, NodeClaim acquisition, shortfalls, idle GPU-hours and per-model traffic against GPU activity, read from the GPU database. Without gpu.enabled it does nothing |
| featureFlags.enableNodeRecommendationsPreview | Boolean | false   | Preview. If true, the worker stores dead and long-idle nodes as node consolidation recommendations, the API server serves them, and the dashboard shows a Recommendations tab. Cards need the worker to watch all namespaces |

### Prometheus Rules

| Key                                                      | Type    | Default | Description                                                                                                                                          |
| -------------------------------------------------------- | ------- | ------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| prometheusRule.enabled                                   | Boolean | false   | If true, renders the `thoras-templates` PrometheusRule (Prometheus Operator) with an alert for ClusterAIScaleTemplates that stop reconciling successfully. If `featureFlags.enableGrouping` is also true, renders the `thoras-grouping` PrometheusRule with alerts for grouping rules. Needs the PrometheusRule CRD, a Prometheus whose rule selectors pick up the rules and the release namespace, and a scrape of the operator's metrics. The alerts cannot fire while no operator pod is up; alert on the operator Deployment for that |
| prometheusRule.additionalLabels                          | Object  | {}      | Labels added to the PrometheusRules, e.g. to match your Prometheus `ruleSelector`                                                                    |
| prometheusRule.alertLabels                               | Object  | {}      | Labels added to every alert, e.g. for Alertmanager routing. The labels an alert sets itself (`severity`, and `rule`, `reason` or `template`) are ignored here |
| prometheusRule.templates.lastSuccessAgeSeconds           | Number  | 1800    | Alert when a ClusterAIScaleTemplate last reconciled successfully more than this many seconds ago, or never has, for 10 minutes. This covers a template that keeps failing, such as one whose `includedNamespaces` names a missing namespace. A healthy template reconciles about every 10 minutes; raise this if a pass takes longer than about 19 minutes. Needs Prometheus to scrape `thoras_operator_template_last_success_timestamp_seconds` from the operator; with an operator version that does not export it, the alert never fires |
| prometheusRule.grouping.admissionLatencyP99Seconds       | Number  | 1       | Alert when the pod webhook's p99 admission latency stays above this many seconds for 10 minutes                                                      |
| prometheusRule.grouping.admissionErrorRatio              | Number  | 0.01    | Alert when this share of pod admissions times out or fails with an error for 10 minutes                                                              |
| prometheusRule.grouping.oomKillsPerHour                  | Number  | 0       | Alert when more grouped pods than this are OOM killed in an hour, per rule                                                                           |
| prometheusRule.grouping.unschedulablePods                | Number  | 0       | Alert when more grouped pods than this are Pending and unschedulable for 5 minutes, per rule                                                         |
| prometheusRule.grouping.capRatio                         | Number  | 0.9     | Alert when a rule owns more than this share of its `maxGroups`, or all rules more than this share of the operator-wide cap, for 15 minutes           |
| prometheusRule.grouping.groupCreatesPerMinute            | Number  | 30      | Alert when a rule creates more groups a minute than this, averaged over 15 minutes, for 10 minutes                                                   |
| prometheusRule.grouping.groupDeletesPerMinute            | Number  | 30      | Alert when a rule deletes more groups a minute than this, averaged over 15 minutes, for 10 minutes                                                   |
| prometheusRule.grouping.retainedRecommendationAgeSeconds | Number  | 604800  | Alert (severity `info`) when the p95 age of retained recommendations used to size a rule's pods in the last hour is above this many seconds          |

### NetworkPolicy

| Key                          | Type     | Default     | Description                                                                                                                                                                  |
| ---------------------------- | -------- | ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| networkPolicy.enabled        | Boolean  | false       | Render per-component network policies                                                                                                                                        |
| networkPolicy.flavor         | String   | kubernetes  | `kubernetes` renders `networking.k8s.io/v1` `NetworkPolicy`; `cilium` renders `CiliumNetworkPolicy` (`cilium.io/v2`). Any other value fails the render                       |
| networkPolicy.apiServerPorts | []Number | [443, 6443] | Ports the API server actually listens on (post-DNAT). Used by the `kubernetes` flavor to allow egress to the API. Ignored by the `cilium` flavor. Empty list omits the rule. |

### Thoras Forecast

| Key                                          | Type     | Default                | Description                                                                                                                                            |
| -------------------------------------------- | -------- | ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| thorasForecast.serviceAccount.name           | String   | thoras-forecast-worker | Service account name for Thoras forecast worker pod                                                                                                    |
| thorasForecast.imageTag                      | String   | .thorasVersion         | Image tag for Thoras Forecast job                                                                                                                      |
| thorasForecast.skipCache                     | Boolean  | false                  | Directs the forecaster to skip to model cache                                                                                                          |
| thorasForecast.ignoreNewPods                 | Boolean  | true                   | Trains the forecaster on adjusted CPU and memory averages, which leave out pods that are not yet eligible. Set `false` to train on raw usage           |
| thorasForecast.podEligibilityMinRunningTime  | Duration | 2m                     | How long a pod must run before its usage counts in adjusted averages. Counted from pod start, or from first Ready with `podEligibilityFromReady`       |
| thorasForecast.podEligibilityFromReady       | Boolean  | false                  | Counts `podEligibilityMinRunningTime` from when each pod first becomes Ready, so long warm-ups stay out of training. Requires thorasVersion 4.136.0+   |
| thorasForecast.podEligibilityMaxWarmup       | Duration | 2h                     | A pod that has run this long counts even if never Ready (with `podEligibilityFromReady`) or still startup-boosted (with or without it). `0` disables the cap. Requires thorasVersion 4.136.0+; images older than the startup boost release read it only with `podEligibilityFromReady` |
| thorasForecast.enableDecoupledTraining       | Boolean  | true                   | Enables async training mode where forecasts report "needs_training" instead of training inline                                                         |
| thorasForecast.useAstMetricsSeries           | Boolean  | true                   | Enables catalog-free training data fetching via the AST metrics series endpoint                                                                        |
| thorasForecast.useForecasterComputedMetricId | Boolean  | true                   | Computes legacy metric IDs locally in Python instead of fetching from the catalog                                                                      |
| thorasForecast.worker.podAnnotations         | Object   | {}                     | Pod Annotations for Thoras Forecast                                                                                                                    |
| thorasForecast.worker.labels                 | Object   | {}                     | Pod labels for Thoras Forecast                                                                                                                         |
| thorasForecast.worker.replicas               | Number   | unset                  | Number of `thoras-forecast-worker` replicas. Left unset by default so the forecast worker scaler manages replicas; setting a value disables the scaler |
| thorasForecast.worker.pollingInterval        | Number   | 15                     | Polling interval to check for work for `thoras-forecast-workers`                                                                                       |
| thorasForecast.worker.forecastTimeout        | Number   | 600                    | Maximum time (in seconds) spent on a single forecast by the `thoras-forecast-worker`                                                                   |
| thorasForecast.trainingJitterMinutes         | Number   | 0                      | Random jitter (in minutes, 0-120) added to training threshold to desynchronize training jobs                                                           |
| thorasForecast.minLookbackToScale            | Duration | 24h                    | Default lookback window before autonomous scaling, for ASTs that set no `min_lookback_to_scale`. Supports 3h, 180m, 1h30m. With `featureFlags.enableModelGroups` on, ASTs that set `model.group` default to 1h, or to this value if it is lower |
| thorasForecast.prometheus.host               | String   | ::                     | Address the metrics server binds to (dual-stack by default)                                                                                            |

### Thoras Operator

| Key                                                       | Type    | Default                                                                 | Description                                                                                                                                                      |
| --------------------------------------------------------- | ------- | ----------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| thorasOperator.pauseStateMigration.argocdInstanceLabelKey | String  | `"app.kubernetes.io/instance"`                                          | Argo CD instance label key to detach when preserving runtime scaling pause state. Match `application.instanceLabelKey` in `argocd-cm` for custom label tracking. |
| thorasOperator.pauseStateMigration.resources              | Object  | `{"limits":{"memory":"64Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}` | Resources for the scaling pause state migration hook.                                                                                                            |
| thorasOperator.postUpgradeHook.enabled                    | Boolean | true                                                                    | Runs the operator's post-upgrade migration steps as a Job after each upgrade; requires thorasVersion 4.120.0+                                                    |
| thorasOperator.hostNetwork.enabled                        | Boolean | false                                                                   | Runs the operator on the node's network so the API server can reach its webhooks on node IPs; see [Operator on the host network](#operator-on-the-host-network)  |
| thorasOperator.hostNetwork.dnsPolicy                      | String  | ClusterFirstWithHostNet                                                 | Operator `dnsPolicy` when `hostNetwork.enabled`                                                                                                                  |
| thorasOperator.hostNetwork.sourceCIDRs                    | List    | []                                                                      | Addresses the collector admits on the TimescaleDB port for a host-network operator; required with `networkPolicy.enabled` and the `kubernetes` flavor            |
| thorasOperator.grouping.maxGroups                         | Integer | 5000                                                                    | Most group AIScaleTargets all rules may own together, on top of `spec.maxGroups`; `0` removes the cap. Applies with `featureFlags.enableGrouping`                |
| thorasOperator.grouping.maxCreatesPerMinute               | Integer | 60                                                                      | Most group AIScaleTargets one grouping rule may create per minute; `0` removes the limit. Applies with `featureFlags.enableGrouping`                             |
| thorasOperator.serviceAccount.name                        | String  | thoras-operator                                                         | Service account name for Thoras operator pod                                                                                                                     |
| thorasOperator.podAnnotations                             | Object  | {}                                                                      | Pod Annotations for Thoras Operator                                                                                                                              |
| thorasOperator.labels                                     | Object  | {}                                                                      | Pod/service labels for Thoras Operator                                                                                                                           |
| thorasOperator.resources                                  | Object  | {}                                                                      | Specify the resources block. Takes precedence if set.                                                                                                            |
| thorasOperator.limits.memory                              | String  | 4Gi                                                                     | Legacy field for setting Thoras Operator memory limit                                                                                                            |
| thorasOperator.requests.cpu                               | String  | 100m                                                                    | Legacy field for setting Thoras Operator CPU request                                                                                                             |
| thorasOperator.requests.memory                            | String  | 1Gi                                                                     | Legacy field for setting Thoras Operator memory request                                                                                                          |
| thorasOperator.slackErrorsEnabled                         | Boolean | false                                                                   | Determines if error-level logs are sent to `slackWebHookUrl`                                                                                                     |
| thorasOperator.logLevel                                   | String  | Nil                                                                     | Logging level                                                                                                                                                    |
| thorasOperator.queriesPerSecond                           | String  | "50"                                                                    | Sets a maximum threshold for K8s API qps                                                                                                                         |
| thorasOperator.prometheus.enabled                         | Boolean | true                                                                    | Enables a prometheus metric exporter                                                                                                                             |
| thorasOperator.prometheus.port                            | Number  | 9101                                                                    | Port for the prometheus metric exporter                                                                                                                          |
| thorasOperator.pprof.enabled                              | Boolean | false                                                                   | Enable pprof endpoint.                                                                                                                                           |

### External TimescaleDB

When set, the chart skips deploying the in-cluster TimescaleDB and configures
all components to use an external database instead. The TimescaleDB extension
must be pre-installed and managed externally.

| Key                             | Type   | Default | Description                                                                                           |
| ------------------------------- | ------ | ------- | ----------------------------------------------------------------------------------------------------- |
| externalTimescale.dsn           | String | ""      | Full postgres DSN including database name, e.g. `postgres://user:pass@host:5432/tsdb?sslmode=require` |
| externalTimescale.secretRefName | String | ""      | Name of a pre-existing Secret containing the DSN (alternative to `dsn`). Requires `secretRefKey`      |
| externalTimescale.secretRefKey  | String | ""      | Key within the Secret that holds the DSN. Requires `secretRefName`                                    |

### FIPS

| Key          | Type    | Default | Description                                                                                                                                                                           |
| ------------ | ------- | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| fips.enabled | Boolean | false   | Runs the `-fips` image variants and sets `GODEBUG=fips140=on` on Go containers. Requires externalTimescale, cert-manager, and no htpasswd dashboard auth; see [FIPS mode](#fips-mode) |

### Bundled TimescaleDB TLS

Off by default: components connect to the bundled TimescaleDB in plaintext.
With `metricsCollector.timescale.tls.enabled: true`, cert-manager issues a
server certificate for the `timescale` Service from the chart's own CA
(`thoras-timescale-ca`, separate from the webhook CA), Postgres starts with
`ssl=on`, and the api-server, operator, and worker connect with
`sslmode=<metricsCollector.timescale.tls.sslmode>` (default `verify-full`) and
that CA. Requires `thorasOperator.webhookCertGen.certManager.enabled: true`.
Postgres still accepts plaintext connections from other clients. Not applied
under `externalTimescale`; put `sslmode` in that DSN.

Existing installs: the database and the components restart in the same
release, and `verify-full` clients fail until the database is back with
`ssl=on`. Enable in two steps; fresh installs can set `verify-full` directly.

```bash
helm upgrade ... --set metricsCollector.timescale.tls.enabled=true \
                 --set metricsCollector.timescale.tls.sslmode=prefer
# after every pod is Ready; only the components restart
helm upgrade ... --set metricsCollector.timescale.tls.sslmode=verify-full
```

Certificate lifetimes default to 10 years (`tls.duration`, `tls.ca.duration`);
cert-manager renews at two thirds. The `timescale-tls-reload` sidecar in the
`metrics-collector` pod runs `pg_reload_conf()` at start and whenever the
mounted Secret changes, so a renewal takes effect within about a minute
without a restart. Sidecar resources: `metricsCollector.timescale.tls.reload.resources`.

An expired server certificate fails every api-server, operator, and worker
connection with `certificate has expired`. Renew it; the sidecar reloads
Postgres within a minute:

```bash
cmctl renew thoras-timescale-tls -n thoras   # or: kubectl delete secret thoras-timescale-tls -n thoras
```

### Thoras Metrics Collector

| Key                                                             | Type    | Default          | Description                                                                                  |
| --------------------------------------------------------------- | ------- | ---------------- | -------------------------------------------------------------------------------------------- |
| metricsCollector.serviceAccount.name                            | String  | thoras-collector | Service account name for Thoras collector pod                                                |
| metricsCollector.persistence.enabled                            | Bool    | false            | Enables persistence for Thoras metrics collector                                             |
| metricsCollector.persistence.volumeName                         | String  | ""               | PV name for PVC. Keep blank if using dynamic provisioning                                    |
| metricsCollector.persistence.createEFSStorageClass.fileSystemId | String  | ""               | Create dynamic PV provisioner for EFS by specifying EFS id                                   |
| metricsCollector.persistence.storageClassName                   | String  | ""               | Storage class for PVC                                                                        |
| metricsCollector.persistence.pvcStorageRequestSize              | String  | "3Gi"            | Inform PV backend of minimal volume requirements                                             |
| metricsCollector.persistence.accessMode                         | String  | "ReadWriteOnce"  | The accessMode applied to the PVC                                                            |
| metricsCollector.podAnnotations                                 | Object  | {}               | Pod Annotations for Thoras metrics collector                                                 |
| metricsCollector.disruptionProtection.clusterAutoscaler         | Boolean | true             | Adds `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"` to the bundled database pod. See [Keeping autoscalers from moving the bundled database](#keeping-autoscalers-from-moving-the-bundled-database)|
| metricsCollector.disruptionProtection.karpenter                 | Boolean | false            | Adds `karpenter.sh/do-not-disrupt: "true"` to the bundled database pod. Read the trade-offs in [Keeping autoscalers from moving the bundled database](#keeping-autoscalers-from-moving-the-bundled-database)|
| metricsCollector.labels                                         | Object  | {}               | Pod/service labels for Thoras metrics collector                                              |
| metricsCollector.env                                            | List    | []               | Extra env vars appended to every container in the metrics-collector Deployment               |
| metricsCollector.timescale.image                                | String  | timescaledb      | Timescale image                                                                              |
| metricsCollector.timescale.imageTag                             | String  | 2.28.5-pg16      | Timescale image tag. Keep it matching extensionVersion                                       |
| metricsCollector.timescale.extensionVersion                     | String  | 2.28.5           | Extension version services upgrade to, external DB included. Match imageTag                  |
| metricsCollector.timescale.name                                 | String  | timescale        | Timescale container name                                                                     |
| metricsCollector.timescale.containerPort                        | Number  | 5432             | Timescale port                                                                               |
| metricsCollector.timescale.tls.enabled                          | Boolean | false            | TLS to the bundled TimescaleDB; requires `thorasOperator.webhookCertGen.certManager.enabled` |
| metricsCollector.timescale.tls.sslmode                          | String  | verify-full      | Component sslmode: prefer, require, verify-ca, or verify-full                                |
| metricsCollector.timescale.tls.duration                         | String  | 87600h           | Server certificate lifetime                                                                  |
| metricsCollector.timescale.tls.ca.duration                      | String  | 87600h           | Lifetime of the CA that signs the server certificate                                         |
| metricsCollector.blobService.port                               | Number  | 80               | Blob service external port                                                                   |
| metricsCollector.blobService.logLevel                           | String  | info             | Logging level                                                                                |
| metricsCollector.blobService.containerPort                      | Number  | 8080             | Blob service internal port                                                                   |
| metricsCollector.blobService.pprof.enabled                      | Boolean | false            | Enable pprof endpoint.                                                                       |
| metricsCollector.slackErrorsEnabled                             | Boolean | false            | Determines if error-level logs are sent to `slackWebHookUrl`                                 |
| metricsCollector.init.imageTag                                  | String  | latest           | Image tag for metrics collector init container                                               |

### Thoras API Server

| Key                                            | Type    | Default    | Description                                                             |
| ---------------------------------------------- | ------- | ---------- | ----------------------------------------------------------------------- |
| thorasApiServerV2.serviceAccount.name          | String  | thoras-api | Service account name for Thoras api service pod                         |
| thorasApiServerV2.podAnnotations               | Object  | {}         | Pod Annotations for Thoras API                                          |
| thorasApiServerV2.labels                       | Object  | {}         | Pod/service labels for Thoras API                                       |
| thorasApiServerV2.containerPort                | Number  | 8080       | Thoras API port                                                         |
| thorasApiServerV2.port                         | Number  | 80         | Thoras API service port                                                 |
| thorasApiServerV2.resources                    | Object  | {}         | Specify the resources block. Takes precedence if set.                   |
| thorasApiServerV2.limits.memory                | String  | 4Gi        | Legacy field for setting Thoras API memory limit                        |
| thorasApiServerV2.requests.cpu                 | String  | 128m       | Legacy field for setting Thoras API CPU request                         |
| thorasApiServerV2.requests.memory              | String  | 1Gi        | Legacy field for setting Thoras API memory request                      |
| thorasApiServerV2.slackErrorsEnabled           | Boolean | false      | Determines if error-level logs are sent to `slackWebHookUrl`            |
| thorasApiServerV2.logLevel                     | String  | Nil        | Logging level                                                           |
| thorasApiServerV2.queriesPerSecond             | String  | "50"       | Sets a maximum threshold for K8s API qps                                |
| thorasApiServerV2.prometheus.enabled           | Boolean | true       | Enables a prometheus metric scrape point                                |
| thorasApiServerV2.pprof.enabled                | Boolean | false      | Enable pprof endpoint.                                                  |
| thorasApiServerV2.enableViewCacheQueryLiveJoin | Boolean | true       | Enables AST view queries joining view cache results with live k8s state |
| thorasApiServerV2.requestTimeout               | String  | "30s"      | How long a `/v1` API request may run, after any dashboard queue wait, before its database work is cancelled and it fails. Log streams, chat, exports and the metric timeseries read are exempt. A non-negative duration with a unit, such as "30s" or "1m30s"; 0 disables it. If 0 (no deadline), set `thorasMcp.requestTimeout` to the longest the MCP should wait; if above 110s, set it higher than this value |

### Thoras Worker

| Key                                                  | Type    | Default       | Description                                                                                                                                                                     |
| ---------------------------------------------------- | ------- | ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| thorasWorker.serviceAccount.name                     | String  | thoras-worker | Service account name for Thoras worker pod                                                                                                                                      |
| thorasWorker.serviceAccount.annotations              | Object  | {}            | Annotations for the worker service account, e.g. `eks.amazonaws.com/role-arn` for IRSA                                                                                          |
| thorasWorker.podAnnotations                          | Object  | {}            | Pod Annotations for Thoras worker                                                                                                                                               |
| thorasWorker.labels                                  | Object  | {}            | Pod/service labels for Thoras worker                                                                                                                                            |
| thorasWorker.resources                               | Object  | {}            | Specify the resources block. Takes precedence if set.                                                                                                                           |
| thorasWorker.limits.memory                           | String  | 4Gi           | Legacy field for setting Thoras Worker memory limit                                                                                                                             |
| thorasWorker.requests.cpu                            | String  | 128m          | Legacy field for setting Thoras Worker CPU request                                                                                                                              |
| thorasWorker.requests.memory                         | String  | 1Gi           | Legacy field for setting Thoras Worker memory request                                                                                                                           |
| thorasWorker.slackErrorsEnabled                      | Boolean | false         | Determines if error-level logs are sent to `slackWebHookUrl`                                                                                                                    |
| thorasWorker.forecastRescueMaxAttempts               | Number  | 3             | Times a stuck or released forecast may be fast-tracked to the head of the queue before it falls back to its normal schedule; applies to the worker and the API server; -1 disables the cap |
| thorasWorker.logLevel                                | String  | Nil           | Logging level                                                                                                                                                                   |
| thorasWorker.queriesPerSecond                        | String  | "50"          | Sets a maximum threshold for K8s API qps                                                                                                                                        |
| thorasWorker.prometheus.enabled                      | Boolean | true          | Enables a prometheus metric exporter                                                                                                                                            |
| thorasWorker.prometheus.port                         | Number  | 9102          | Port for the prometheus metric exporter                                                                                                                                         |
| thorasWorker.enableMetricIntegrityWorker             | Boolean | true          | Enable metric integrity worker                                                                                                                                                  |
| thorasWorker.enableDeploymentMonitorWorker           | Boolean | true          | Enable deployment monitor worker                                                                                                                                                |
| thorasWorker.maxTimeseriesMetricCacheSizeMb          | Number  | 1000          | Configure cache size that triggers LRU eviction                                                                                                                                 |
| thorasWorker.enableUnifiedAstUtilizationMonitor      | Boolean | true          | Enable the unified AST utilization monitor                                                                                                                                      |
| thorasWorker.enableAstViewCacheStateReconcilerWorker | Boolean | true          | Enable view cache state reconciler jobs                                                                                                                                         |
| thorasWorker.kubeletInsecureTLS                      | Boolean | false         | Skip verifying kubelet serving certificates when reading ephemeral-storage usage. Only for clusters whose kubelets self-sign them, such as minikube and kind                   |
| thorasWorker.pprof.enabled                           | Boolean | false         | Enable pprof endpoint.                                                                                                                                                          |
| thorasWorker.enableCostAndUsageCollector             | Boolean | false         | Enable the nightly AWS Cost Explorer cost and usage collector. In per-cluster mode, requires an IRSA or Pod Identity role granting `ce:GetCostAndUsage`, or `sts:AssumeRole` on `costExplorerRoleArn` when that is set                                         |
| thorasWorker.costExplorerFilter                      | String  | ""            | Cost allocation tag identifying this cluster's spend, as `TAG_KEY=TAG_VALUE`. Empty resolves the tag from node labels                                                           |
| thorasWorker.enableHourlyCostCollector               | Boolean | false         | Enable hourly AWS Cost Explorer collection for the hourly cost graph. Needs hourly granularity for all AWS services enabled in Cost Explorer preferences, which AWS charges for |
| thorasWorker.costExplorerRoleArn                     | String  | ""            | Role the Cost Explorer calls assume when billing is only visible from another account, such as the organization's payer. The worker's role needs `sts:AssumeRole` on it, and it needs `ce:GetCostAndUsage`. Queries are then limited to this cluster's account. Empty uses the worker's own credentials |
| thorasWorker.costExplorerRoleExternalId              | String  | ""            | External ID the role's trust policy requires, if any |
| thorasWorker.httpsEgressCidrs                       | list    | ["0.0.0.0/0"] | CIDRs the NetworkPolicy lets the worker reach on `443` for Cost Explorer and the console, when it uses either. Empty opens nothing. |
| thorasWorker.costExplorerMode                        | String  | per-cluster   | `per-cluster` calls Cost Explorer with the worker's AWS credentials. `console` sends each query through the console this cluster syncs to; needs `cloudSync`, a console with `consoleApi.costExplorer.enabled`, and worker and console images from a platform release with console mode; older images ignore this setting |
| thorasWorker.costExplorerBillingViewArn              | String  | ""            | Custom billing view the collectors read, such as one shared from the management account. Empty reads the primary view. Per-cluster mode only, like the role values. Older worker images ignore this setting |
| thorasWorker.enableCurIngestion                      | Boolean | false         | Ingest each workload's billed cost every 6h from the organization's AWS CUR 2.0 Data Export (Parquet, hourly, with resource IDs and split cost allocation data). Requires `curBucket` and `curExportName`. With `networkPolicy.enabled`, `thorasWorker.extraEgressRules` must allow HTTPS to S3 and STS |
| thorasWorker.curBucket                               | String  | ""            | S3 bucket the CUR export delivers to |
| thorasWorker.curPrefix                               | String  | ""            | S3 path prefix set on the CUR export, if any |
| thorasWorker.curExportName                           | String  | ""            | Name of the CUR export |
| thorasWorker.curRegion                               | String  | "us-east-1"   | Region of `curBucket` |
| thorasWorker.curRoleArn                              | String  | ""            | Role the CUR reads assume, usually in the payer account that owns the bucket. The worker's role needs `sts:AssumeRole` on it, and it needs `s3:ListBucket` and `s3:GetObject` on the export. Empty uses the worker's own credentials |
| thorasWorker.curRoleExternalId                       | String  | ""            | External ID the CUR role's trust policy requires, if any |
| thorasWorker.curClusterName                          | String  | ""            | EKS cluster name whose CUR rows to ingest. Empty uses the cluster named by `costExplorerFilter` when it is an `aws:eks:cluster-name` tag, then node labels |
| thorasWorker.metricCollectionMaxWorkers              | Number  | 75            | Maximum concurrent workers for the `metric_collection` River queue, per worker replica. Raising it adds DB write pressure during collection cycles |
| thorasWorker.metricCollectionPoolThreshold           | String  | "0.85"        | DB pool utilization ratio (0 < x < 1) above which metric collection jobs wait for headroom. "0" turns the gate off |

### GPU Collection

| Key                            | Type    | Default                                                      | Description |
| ------------------------------ | ------- | ------------------------------------------------------------ | ----------- |
| gpu.enabled                    | Boolean | false                                                        | Run the `thoras-gpu-worker` Deployment, its ServiceAccount, a read-only ClusterRole and binding, a Service, with `serviceMonitor.enabled` a ServiceMonitor, and with `networkPolicy.enabled` a NetworkPolicy; and the GPU database: the `thoras-gpu-database` Deployment, ServiceAccount, Service and PVC, with `networkPolicy.enabled` a NetworkPolicy. Off renders none of them; turning it off or uninstalling keeps the PVC and its data, which `kubectl delete pvc thoras-gpu-database-data -n <namespace>` removes. Fails with `fips.enabled`; see [The GPU database](#the-gpu-database) |
| gpu.prometheus.url             | String  | ""                                                           | Prometheus HTTP API base URL holding DCGM exporter and Triton series. Must be `http://` or `https://` with a host. Empty skips those collectors |
| gpu.collectionInterval         | String  | 5m                                                           | How often each GPU collector runs, as a Go duration. See [Sizing the database](#sizing-the-database) |
| gpu.retention                  | String  | 1440h                                                        | How long GPU rows are kept before the GPU worker deletes them, as a Go duration (1440h is 60 days) |
| gpu.maxStorageMB               | Number  | 2048                                                         | Total size of the GPU tables, in MB, above which the GPU worker pauses GPU writes until retention or compression brings them back under. Must be above 0. Sizes the GPU database's PVC unless `gpu.database.persistence.size` is set; see [Sizing the database](#sizing-the-database) |
| gpu.database.persistence.size  | String  | ""                                                           | GPU database PVC size in whole `Mi`, `Gi` or `Ti`, such as `5Gi`. Empty derives `gpu.maxStorageMB` plus 50%, rounded up to whole Gi (3Gi at the default). Fails below `gpu.maxStorageMB` plus 25% |
| gpu.database.persistence.storageClassName | String | ""                                               | StorageClass for the GPU database PVC. Empty uses `metricsCollector.persistence.storageClassName`, else the cluster's default |
| gpu.database.resources         | Object  | requests `cpu: 100m`, `memory: 256Mi`; limits `memory: 512Mi` | Resources for the GPU database container. Postgres memory settings are tuned to the limit only when the volume is first initialized |
| gpu.worker.postgresqlMaxConns  | Number  | 4                                                            | Connection pool size for the GPU worker on the GPU database, separate from the main worker's |
| gpu.worker.replicas            | Number  | 1                                                            | Number of `thoras-gpu-worker` replicas. Keep at 1: each replica runs every GPU collector, so more store duplicate rows unless the worker image coordinates them |
| gpu.worker.resources           | Object  | requests `cpu: 100m`, `memory: 512Mi`; limits `memory: 2Gi`  | Resources for the GPU worker container. Memory peaks at startup, when the worker lists every pod in the cluster; see [Sizing the GPU worker](#sizing-the-gpu-worker) |
| gpu.worker.nodeSelector        | Object  | {}                                                           | Merged over the global `nodeSelector`; these keys win |
| gpu.worker.tolerations         | Array   | []                                                           | Added to the global `tolerations` |
| gpu.worker.extraEgressRules    | Array   | []                                                           | Extra NetworkPolicy egress rules for the GPU worker, such as a proxy in front of Prometheus |
| gpu.worker.extraIngressRules   | Array   | []                                                           | Extra NetworkPolicy ingress rules for the GPU worker, such as a Prometheus in another namespace scraping its metrics port |

### Thoras Config Controller

| Key                                          | Type    | Default                                                                                                           | Description                                                                                             |
| -------------------------------------------- | ------- | ----------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| thorasConfigController.enabled               | Boolean | true                                                                                                              | Deploy the controller. Disabling requires every credential to be pinned or point at an existing Secret  |
| thorasConfigController.serviceAccount.name   | String  | thoras-config-controller                                                                                          | Service account name for the controller pod                                                             |
| thorasConfigController.podAnnotations        | Object  | {}                                                                                                                | Pod annotations for the controller                                                                      |
| thorasConfigController.labels                | Object  | {}                                                                                                                | Pod/service labels for the controller                                                                   |
| thorasConfigController.replicas              | Number  | 1                                                                                                                 | Number of `thoras-config-controller` replicas to use                                                    |
| thorasConfigController.resources             | Object  | {}                                                                                                                | Specify the resources block. Takes precedence if set.                                                   |
| thorasConfigController.limits.memory         | String  | 256Mi                                                                                                             | Legacy field for setting the controller memory limit                                                    |
| thorasConfigController.requests.cpu          | String  | 10m                                                                                                               | Legacy field for setting the controller CPU request                                                     |
| thorasConfigController.requests.memory       | String  | 64Mi                                                                                                              | Legacy field for setting the controller memory request                                                  |
| thorasConfigController.logLevel              | String  | info                                                                                                              | Logging level                                                                                           |
| thorasConfigController.prometheus.enabled    | Boolean | true                                                                                                              | Enables a prometheus metric exporter                                                                    |
| thorasConfigController.prometheus.port       | Number  | 9103                                                                                                              | Port for the prometheus metric exporter                                                                 |
| thorasConfigController.pprof.enabled         | Boolean | false                                                                                                             | Enable pprof endpoint.                                                                                  |
| thorasConfigController.enableSeeding         | Boolean | true                                                                                                              | Write seeded and migrated values into the managed Secret                                                |
| thorasConfigController.enableRestartRollouts | Boolean | true                                                                                                              | Apply rollouts. With this off the controller logs the diffs it would apply but touches nothing          |
| thorasConfigController.pollInterval          | String  | 30s                                                                                                               | Interval between reconcile ticks                                                                        |
| thorasConfigController.rolloutDebounce       | String  | 10s                                                                                                               | Coalescing window after a change before a rollout starts                                                |
| thorasConfigController.rolloutTimeout        | String  | 5m                                                                                                                | Per-workload deadline for eviction plus replacement readiness. A tier that overruns aborts the sequence |
| thorasConfigController.restartOrder          | Array   | metrics-collector, thoras-api-server-v2, thoras-operator, thoras-worker, thoras-forecast-worker, thoras-dashboard | Strict sequential restart tiers. Unlisted workloads are restarted last, together                        |
| thorasConfigController.restartExclude        | Array   | [thoras-config-controller]                                                                                        | Workloads never restarted. The controller always excludes itself, listed or not                         |

### Thoras Dashboard

| Key                                                          | Type    | Default                      | Description                                                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------------------------------------------------ | ------- | ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| thorasDashboard.enabled                                      | Bool    | true                         | Enables the Thoras Dashboard                                                                                                                                                                                                                                                                                                                                                                                |
| thorasDashboard.serviceAccount.create                        | Bool    | true                         | Creates a Thoras-maintained service account for the Thoras Dashboard pod                                                                                                                                                                                                                                                                                                                                    |
| thorasDashboard.serviceAccount.name                          | String  | thoras-dashboard             | Service account name for Thoras Dashboard pod                                                                                                                                                                                                                                                                                                                                                               |
| thorasDashboard.rbac.create                                  | Bool    | true                         | Creates cluster role for Thoras Dashboard pod                                                                                                                                                                                                                                                                                                                                                               |
| thorasDashboard.podAnnotations                               | Object  | {}                           | Pod Annotations for Thoras Dashboard                                                                                                                                                                                                                                                                                                                                                                        |
| thorasDashboard.labels                                       | Object  | {}                           | Pod/service labels for Thoras Dashboard                                                                                                                                                                                                                                                                                                                                                                     |
| thorasDashboard.containerPort                                | Number  | 8080                         | Container port for the Thoras Dashboard. Owned by the oauth2-proxy sidecar when `thorasDashboard.auth.enabled` (default), otherwise by nginx directly.                                                                                                                                                                                                                                                      |
| thorasDashboard.port                                         | Number  | 80                           | Thoras Dashboard service port                                                                                                                                                                                                                                                                                                                                                                               |
| thorasDashboard.resources                                    | Object  | {}                           | Specify the resources block. Takes precedence if set.                                                                                                                                                                                                                                                                                                                                                       |
| thorasDashboard.limits.memory                                | String  | 2Gi                          | Legacy field for setting Thoras Dashboard memory limit                                                                                                                                                                                                                                                                                                                                                      |
| thorasDashboard.requests.cpu                                 | String  | 100m                         | Legacy field for setting Thoras Dashboard CPU request                                                                                                                                                                                                                                                                                                                                                       |
| thorasDashboard.requests.memory                              | String  | 128Mi                        | Legacy field for setting Thoras Dashboard memory request                                                                                                                                                                                                                                                                                                                                                    |
| thorasDashboard.service.type                                 | String  | ClusterIP                    | Type of Service to use                                                                                                                                                                                                                                                                                                                                                                                      |
| thorasDashboard.service.annotations                          | Object  | {}                           | Service annotations                                                                                                                                                                                                                                                                                                                                                                                         |
| thorasDashboard.service.clusterIP                            | String  | nil                          | Service clusterIP when type is ClusterIP                                                                                                                                                                                                                                                                                                                                                                    |
| thorasDashboard.service.loadBalancerIP                       | String  | nil                          | Service loadBalancerIP when type is LoadBalancer                                                                                                                                                                                                                                                                                                                                                            |
| thorasDashboard.service.loadBalancerSourceRanges             | List    | nil                          | Service loadBalancerSourceRanges when type is LoadBalancer                                                                                                                                                                                                                                                                                                                                                  |
| thorasDashboard.service.externalIPs                          | List    | nil                          | Service externalIPs                                                                                                                                                                                                                                                                                                                                                                                         |
| thorasDashboard.auth.enabled                                 | Bool    | true                         | Fronts the dashboard with an oauth2-proxy sidecar. Disable to run your own auth                                                                                                                                                                                                                                                                                                                             |
| thorasDashboard.auth.mode                                    | String  | htpasswd                     | `htpasswd` (chart-managed username+password) or `oidc` (OIDC via your IdP). Fields under the unused mode's block are silently ignored                                                                                                                                                                                                                                                                       |
| thorasDashboard.auth.cookieSecure                            | Bool    | false                        | Marks session cookies as Secure. Recommended enabled in production. Requires TLS at the edge and breaks Safari via `kubectl port-forward`. Applies to both modes                                                                                                                                                                                                                                            |
| thorasDashboard.auth.cookieSameSite                          | String  | lax                          | SameSite attribute on the session cookie: `lax`, `strict`, `none`, or `""` to omit it. `strict` can break the OIDC callback; `none` requires `cookieSecure`. Applies to both modes                                                                                                                                                                                                                          |
| thorasDashboard.auth.imageTag                                | String  | v7.15.4-alpine               | oauth2-proxy sidecar image tag. Applies to both modes                                                                                                                                                                                                                                                                                                                                                       |
| thorasDashboard.auth.fipsImageTag                            | String  | v7.15.4-fips                 | oauth2-proxy sidecar image tag used instead of `imageTag` when `fips.enabled` is true                                                                                                                                                                                                                                                                                                                       |
| thorasDashboard.auth.resources                               | Object  | see values.yaml              | oauth2-proxy sidecar resources                                                                                                                                                                                                                                                                                                                                                                              |
| thorasDashboard.auth.extraArgs                               | List    | []                           | Extra flags appended to the sidecar's `args` verbatim. Applies to both modes. Flags here override any equivalent directive in the chart-generated `oauth2-proxy.cfg`                                                                                                                                                                                                                                        |
| thorasDashboard.auth.htpasswd.username                       | String  | thoras                       | Login username under `mode: htpasswd`                                                                                                                                                                                                                                                                                                                                                                       |
| thorasDashboard.auth.htpasswd.password                       | String  | ""                           | Dashboard login password. Seeded by config-controller if empty. Setting a value overrides any existing value on the next `helm upgrade`. Config-controller rolls the dashboard automatically (see [rotating secrets](#rotating-secrets)). `thorasDashboard.auth.htpasswd.existingSecret` takes precedence                                                                                                   |
| thorasDashboard.auth.htpasswd.cookieSecret                   | String  | ""                           | Session cookie secret; 16, 24, or 32 bytes (`openssl rand -base64 32`). Seeded by config-controller if empty. Setting a value overrides any existing value on the next `helm upgrade`. Config-controller rolls the dashboard automatically, which invalidates all logged-in dashboard sessions (see [rotating secrets](#rotating-secrets)). `thorasDashboard.auth.htpasswd.existingSecret` takes precedence |
| thorasDashboard.auth.htpasswd.existingSecret.secretName      | String  | ""                           | Read the htpasswd password + cookie secret from this pre-existing externally managed secret. Required keys documented below                                                                                                                                                                                                                                                                                 |
| thorasDashboard.auth.htpasswd.existingSecret.passwordKey     | String  | dashboard-auth-password      | Key inside `existingSecret.secretName` that holds the password                                                                                                                                                                                                                                                                                                                                              |
| thorasDashboard.auth.htpasswd.existingSecret.cookieSecretKey | String  | dashboard-auth-cookie-secret | Key inside `existingSecret.secretName` that holds the cookie secret                                                                                                                                                                                                                                                                                                                                         |
| thorasDashboard.auth.htpasswd.initImage.imageTag             | String  | 2.4.68-alpine3.24            | httpd image tag for the init container that regenerates the htpasswd file at pod start                                                                                                                                                                                                                                                                                                                      |
| thorasDashboard.auth.htpasswd.initImage.resources            | Object  | see values.yaml              | htpasswd init container resources                                                                                                                                                                                                                                                                                                                                                                           |
| thorasDashboard.auth.oidc.provider                           | String  | oidc                         | oauth2-proxy provider name (`oidc`, `entra-id`, ...). Okta uses `oidc`; there is no Okta-specific provider                                                                                                                                                                                                                                                                                                  |
| thorasDashboard.auth.oidc.issuerURL                          | String  | ""                           | OIDC issuer URL. Required under `mode: oidc`                                                                                                                                                                                                                                                                                                                                                                |
| thorasDashboard.auth.oidc.redirectURL                        | String  | ""                           | External redirect URL registered on your IdP app. Required under `mode: oidc`                                                                                                                                                                                                                                                                                                                               |
| thorasDashboard.auth.oidc.emailDomains                       | List    | ["*"]                        | Allowed login email domains. Rendered as repeated oauth2-proxy `email_domains` entries                                                                                                                                                                                                                                                                                                                      |
| thorasDashboard.auth.oidc.skipProviderButton                 | Bool    | true                         | Skip oauth2-proxy's provider-choice landing page (safe under OIDC)                                                                                                                                                                                                                                                                                                                                          |
| thorasDashboard.auth.oidc.insecureAllowUnverifiedEmail       | Bool    | false                        | Allow login for accounts with unverified email addresses                                                                                                                                                                                                                                                                                                                                                    |
| thorasDashboard.auth.oidc.existingSecret.secretName          | String  | ""                           | Pre-existing externally managed secret with the IdP client credentials + cookie secret. Required under `mode: oidc`; the chart never generates these. Required keys documented below                                                                                                                                                                                                                        |
| thorasDashboard.auth.oidc.existingSecret.clientIDKey         | String  | client-id                    | Key inside `existingSecret.secretName` that holds the OIDC client ID                                                                                                                                                                                                                                                                                                                                        |
| thorasDashboard.auth.oidc.existingSecret.clientSecretKey     | String  | client-secret                | Key inside `existingSecret.secretName` that holds the OIDC client secret                                                                                                                                                                                                                                                                                                                                    |
| thorasDashboard.auth.oidc.existingSecret.cookieSecretKey     | String  | cookie-secret                | Key inside `existingSecret.secretName` that holds the session cookie secret                                                                                                                                                                                                                                                                                                                                 |
| thorasDashboard.ingress.enabled                              | Bool    | false                        | Enables Ingress for the Dashboard                                                                                                                                                                                                                                                                                                                                                                           |
| thorasDashboard.ingress.ingressClassName                     | String  | nginx                        | IngressClass to use for the Dashboard Ingress                                                                                                                                                                                                                                                                                                                                                               |
| thorasDashboard.ingress.annotations                          | Object  | {}                           | Annotations for the Dashboard Ingress                                                                                                                                                                                                                                                                                                                                                                       |
| thorasDashboard.ingress.hosts                                | List    | see below                    | List of hosts and paths for the Dashboard Ingress                                                                                                                                                                                                                                                                                                                                                           |
| thorasDashboard.ingress.tls                                  | List    | []                           | TLS configuration for the Dashboard Ingress                                                                                                                                                                                                                                                                                                                                                                 |
| thorasDashboard.gatewayAPI.enabled                           | Bool    | false                        | Enables Gateway API HTTPRoute for the Dashboard                                                                                                                                                                                                                                                                                                                                                             |
| thorasDashboard.gatewayAPI.annotations                       | Object  | {}                           | Annotations for the Dashboard HTTPRoute                                                                                                                                                                                                                                                                                                                                                                     |
| thorasDashboard.gatewayAPI.parentRefs                        | List    | see below                    | Gateway references for the HTTPRoute                                                                                                                                                                                                                                                                                                                                                                        |
| thorasDashboard.gatewayAPI.hostnames                         | List    | see below                    | Hostnames for the HTTPRoute                                                                                                                                                                                                                                                                                                                                                                                 |
| thorasDashboard.gatewayAPI.path                              | String  | /                            | Path for the HTTPRoute                                                                                                                                                                                                                                                                                                                                                                                      |
| thorasDashboard.gatewayAPI.pathType                          | String  | PathPrefix                   | Path type for the HTTPRoute                                                                                                                                                                                                                                                                                                                                                                                 |
| thorasDashboard.slackErrorsEnabled                           | Boolean | false                        | Determines if error-level logs are sent to `slackWebHookUrl`                                                                                                                                                                                                                                                                                                                                                |
| thorasDashboard.logLevel                                     | String  | Nil                          | Logging level                                                                                                                                                                                                                                                                                                                                                                                               |
| thorasDashboard.read_only                                    | Bool    | false                        | View-only dashboard: hides write-capable UI features, and nginx answers `403` to API routes that change state |
| thorasDashboard.apiMaxConcurrentRequests                     | Int     | 32                           | API calls one dashboard pod forwards at once; more get `503`. `0` removes the cap; otherwise 1-65535. The api-server also queues and caps dashboard requests |
| thorasDashboard.ingressSources                               | List    | []                           | Sources allowed to reach the dashboard port, in the syntax of `networkPolicy.flavor`. Requires `networkPolicy.enabled`. See [NetworkPolicy](#networkpolicy) |
| thorasDashboard.extras                                       | Object  | {}                           | Additional values to be injected into the Thoras Dashboard config                                                                                                                                                                                                                                                                                                                                           |

### Thoras Monitor

| Key                  | Type   | Default | Description                       |
| -------------------- | ------ | ------- | --------------------------------- |
| thorasMonitor.labels | Object | {}      | Pod labels for Thoras monitor     |
| thorasMonitor.config | String | ""      | Thoras Monitor configuration yaml |

### Thoras MCP Server

| Key                                      | Type    | Default         | Description                                                                                 |
| ---------------------------------------- | ------- | --------------- | ------------------------------------------------------------------------------------------- |
| thorasMcp.enabled                        | Boolean | false           | Runs the Thoras MCP server                                                                  |
| thorasMcp.mode                           | String  | read-only       | `read-only`, or `read-write` to also expose the tools that change cluster state             |
| thorasMcp.auth.token                     | String  | ""              | Client bearer token, pinned in `thoras-helm-values`. Seeded by config-controller when empty |
| thorasMcp.auth.existingSecret.secretName | String  | ""              | Secret holding the client token. Mutually exclusive with `thorasMcp.auth.token`             |
| thorasMcp.auth.existingSecret.secretKey  | String  | mcp-auth-token  | Key of the client token in that Secret                                                      |
| thorasMcp.imageTag                       | String  | Nil             | Overrides `thorasVersion` for the MCP server image                                          |
| thorasMcp.serviceAccount.name            | String  | thoras-mcp      | Service account name for the MCP server pod                                                 |
| thorasMcp.containerPort                  | Number  | 8080            | MCP server port                                                                             |
| thorasMcp.host                           | String  | "::"            | Address the MCP server binds to                                                             |
| thorasMcp.port                           | Number  | 80              | MCP server service port                                                                     |
| thorasMcp.service.annotations            | Object  | {}              | Annotations for the MCP server service                                                      |
| thorasMcp.replicas                       | Number  | 1               | Replica count. The server is stateless                                                      |
| thorasMcp.podAnnotations                 | Object  | {}              | Pod annotations for the MCP server                                                          |
| thorasMcp.labels                         | Object  | {}              | Pod/service labels for the MCP server                                                       |
| thorasMcp.pdb.enabled                    | Boolean | true            | Creates a PodDisruptionBudget (`maxUnavailable: 1` unless set)                              |
| thorasMcp.resources                      | Object  | See values.yaml | Resources block for the MCP server container                                                |
| thorasMcp.logLevel                       | String  | Nil             | Logging level                                                                               |
| thorasMcp.requestTimeout                 | String  | ""              | Timeout for each Thoras API request, such as `30s`. Empty uses the compiled 120s default (30s on older platform versions; set explicitly if overriding the image to an older build). If `thorasApiServerV2.requestTimeout` is 0, set the longest the MCP should wait; if above 110s, set it higher than that value |
| thorasMcp.useGlobalAffinity              | Boolean | true            | Applies the global affinity rules                                                           |
| thorasMcp.affinity                       | Object  | {}              | Component-specific affinity                                                                 |
| thorasMcp.priorityClassName              | String  | ""              | Component-specific priorityClassName                                                        |
| thorasMcp.topologySpreadConstraints      | List    | []              | Component-specific topologySpreadConstraints                                                |
| thorasMcp.extraIngressRules              | List    | []              | Extra ingress rules appended to the MCP server's network policy                             |
| thorasMcp.extraEgressRules               | List    | []              | Extra egress rules appended to the MCP server's network policy                              |

### Telemetry

| Key                                 | Type    | Default                           | Description                                                                                     |
| ----------------------------------- | ------- | --------------------------------- | ----------------------------------------------------------------------------------------------- |
| telemetry.enabled                   | Boolean | false                             | Runs the Fluent Bit forwarder and sends telemetry to Thoras                                     |
| telemetry.endpoint                  | String  | ""                                | HTTPS URL of the Thoras ingest gateway, with no path or `/v1/ingest`                            |
| telemetry.token                     | String  | ""                                | Cluster telemetry token, pinned in `thoras-helm-values`. Never generated                        |
| telemetry.existingSecret.secretName | String  | ""                                | Secret holding the telemetry token. Mutually exclusive with `telemetry.token`                   |
| telemetry.existingSecret.secretKey  | String  | telemetry-token                   | Key of the telemetry token in that Secret                                                       |
| telemetry.proxy                     | String  | ""                                | Proxy for gateway traffic. Empty uses `proxy.httpsProxy`, then `proxy.httpProxy`                |
| telemetry.noProxy                   | String  | ""                                | Hosts that bypass the proxy. Empty uses `proxy.noProxy`                                         |
| telemetry.image.repository          | String  | cr.fluentbit.io/fluent/fluent-bit | Fluent Bit image                                                                                |
| telemetry.image.tag                 | String  | 5.2.1                             | Fluent Bit image tag. Needs 5.2 or later                                                        |
| telemetry.image.pullSecrets         | List    | []                                | Image pull Secret names for a private mirror                                                    |
| telemetry.bufferSizeMB              | Number  | 128                               | Disk buffer for undelivered records, in MB. The oldest records are dropped when it is full      |
| telemetry.retryLimit                | Number  | 60                                | Delivery attempts per batch for network errors, 408 and 5xx, backing off from 5s to 5 minutes   |
| telemetry.listen                    | String  | 0.0.0.0                           | Address the receiver binds to. Set `::` on IPv6-only clusters                                   |
| telemetry.containerPort             | Number  | 9880                              | Receiver port                                                                                   |
| telemetry.port                      | Number  | 80                                | Service port                                                                                    |
| telemetry.logLevel                  | String  | info                              | Fluent Bit log level                                                                            |
| telemetry.podAnnotations            | Object  | {}                                | Pod annotations for the forwarder                                                               |
| telemetry.labels                    | Object  | {}                                | Pod/service labels for the forwarder                                                            |
| telemetry.resources                 | Object  | See values.yaml                   | Resources block for the forwarder container                                                     |
| telemetry.useGlobalAffinity         | Boolean | true                              | Applies the global affinity rules                                                               |
| telemetry.affinity                  | Object  | {}                                | Component-specific affinity                                                                     |
| telemetry.priorityClassName         | String  | ""                                | priorityClassName for the forwarder. The global one doesn't apply                               |
| telemetry.topologySpreadConstraints | List    | []                                | Component-specific topologySpreadConstraints                                                    |
| telemetry.egressCidrs               | List    | [0.0.0.0/0, ::/0]                 | Addresses the network policy allows on the gateway (or proxy) port. Cilium uses it only for IPs |
| telemetry.extraIngressRules         | List    | []                                | Extra ingress rules appended to the forwarder's network policy                                  |
| telemetry.extraEgressRules          | List    | []                                | Extra egress rules appended to the forwarder's network policy                                   |
