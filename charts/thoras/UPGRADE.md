# Upgrading Helm Chart (Breaking changes)

A major chart version change (like v1.2.3 -> v2.0.0) indicates that there is an incompatible breaking change needing manual actions.

**WARNING:** only migrating one major version at a time is supported (v1.x.x to v2.x.x).

This doc provides detailed upgrade and migration instructions.

## Upgrading from 5.8.x and earlier

These notes apply when you skip several minor versions, for example from 5.8.1
to 5.20.0. Read them before you start; the last one covers how to recover if
something goes wrong.

### Operator version 4.133.0 or later is required from chart 5.14.0

From chart 5.14.0 the operator's startup and liveness probes use `/healthz`,
which operator versions before 4.133.0 do not serve. If you pin `thorasVersion`
to an older operator, the operator never passes its startup probe. Remove the
pin to take the chart's default version, or set it to 4.133.0 or later.
`thorasOperator.imageTag` overrides `thorasVersion` for the operator image, so
check it as well.

### Forecast workers before 4.135.0 write pickle models from chart 5.16.0

From chart 5.16.0 the forecast worker no longer gets `WRITE_UBJ_ARTIFACTS`,
because from 4.135.0 it always writes the versioned model format. Forecast
workers before 4.135.0 default that variable to `false`, so if you pin
`thorasVersion` or `thorasForecast.imageTag` to one of them, newly trained
models are written as pickle again. From 4.135.0 the worker refuses to load
pickle models and retrains them. Take 4.135.0 or later, or, while you stay on
an older forecast worker, set the variable yourself:

```yaml
env:
  - name: WRITE_UBJ_ARTIFACTS
    value: "true"
```

Remove the entry once the forecast worker runs 4.135.0 or later.

### Stored metrics are lost unless persistence is on

Chart 5.17.0 moves the bundled TimescaleDB to `2.28.5-pg16`, so upgrading from
an earlier chart recreates the metrics collector pod. With `metricsCollector.persistence.enabled`
set to `false` (the default), the database lives on an `emptyDir` and its
history is lost. If you need the history, take a backup with `pg_dump` before
you upgrade and restore it afterwards, as described in
[Rotating the generated credentials after upgrading](#rotating-the-generated-credentials-after-upgrading).
Turning persistence on for an existing installation also starts an empty
database, so it needs the same backup and restore.

Chart 5.20.0 recreates the collector pod once more when upgrading from an
earlier chart, with `--reuse-values` too: its blob-service container no longer
sets `SERVICE_CHART_VERSION` and `SERVICE_PLATFORM_VERSION`. With persistence
off, history is lost again, so the same backup applies. After 5.20.0, a chart
release that changes neither `thorasVersion` nor the TimescaleDB image no
longer recreates the pod; one that changes either still does.

Chart 5.20.0 also adds `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"`
to a collector pod with the bundled database, since
`metricsCollector.disruptionProtection.clusterAutoscaler` defaults to `true`.
Upgrades with `--reuse-values` don't get the annotation until you set the value.

### Stricter validation for AIScaleTargets and templates

The CRDs now refuse forms that older operators accepted or wrote:

- `limit.ratio` must be a plain decimal such as `"1.5"`, or `infer` (from 5.9.0).
  Quantity forms such as `"1500m"` are refused. Operator 4.129.0 and earlier
  store ratios set in a ClusterAIScaleTemplate in this form on the
  AIScaleTargets they generate. From 5.20.0 it must also be at most `100`.
- DaemonSetAutoscaler `limit.ratio` follows the same rules from 5.20.0: a plain
  decimal of at most `100`, or `infer`. Quantity forms are refused.
- `forecast_blocks` must be given in minutes or hours, such as `15m` or `1h`.
  Values in seconds, such as `90s`, are refused (from 5.8.2).

Objects already stored in the old form keep working. The upgraded operator
rewrites the AIScaleTargets it generates from templates. Hand-written objects
are protected by CRD validation ratcheting, so unchanged re-applies and edits
to unrelated fields still succeed. See
[`recreate_resources` values are validated](#recreate_resources-values-are-validated)
for the Kubernetes versions where ratcheting is available. New objects, and
changes to these fields, must use the new form. The `forecast_blocks` check
covers the whole `model` block, so convert `forecast_blocks` before you change
any other field under `model`. To find manifests that would
be refused, run them through `kubectl apply --server-side --dry-run=server`
after the upgrade.

The ratio cap of `100` from 5.20.0 is also enforced by the operator's
admission webhook, which has no ratcheting: an AIScaleTarget or
DaemonSetAutoscaler stored with a larger ratio can't be updated, in any field,
until its ratio is lowered.

### Job and bare pods are sized only at creation from 5.20.0

From operator 4.139.0 (chart 5.20.0), Thoras never evicts or resizes in place a
bare pod, a Job's pod, or any pod whose `restartPolicy` isn't `Always`. An
AIScaleTarget that selects such pods by label now sets their requests only when
each pod is created. This applies whether or not `featureFlags.enableGrouping`
is on.

### Roll forward, do not roll back

A `helm rollback` to 5.8.x after this upgrade does not restore a working
release:

- With persistence on, the older TimescaleDB cannot open a database already
  upgraded to 2.28.5. The operator, API server and worker crash-loop with
  `could not access file "$libdir/timescaledb-2.28.5"`.
- The rollback can fail partway, leaving the CRDs on the old schema and the
  release marked as failed.

If the upgrade fails, fix the cause and run the upgrade again. A second
`helm upgrade` to the new version recovers the release, and with persistence on
its data is kept. With persistence off, metrics already lost when the collector
was recreated do not come back; restore your backup if you took one.
For Flux, set `spec.upgrade.remediation.retries: 0` with no rollback
remediation, and allow enough time for the hooks with `spec.timeout: 15m`.

Leave Helm hooks enabled. The pause-state migration hook described below runs
before the upgrade.

## CPU startup boost needs Kubernetes 1.30 from 5.23.0

From chart 5.23.0, `featureFlags.enableCpuStartupBoost`, which turns on the
preview CPU startup boost, grants the operator `patch` on pods and installs a
ValidatingAdmissionPolicy that limits that patch to the
`thoras.ai/startup-boost` annotation. ValidatingAdmissionPolicy needs Kubernetes
1.30 or later. With the flag on, `helm install` and `helm upgrade` on an older
cluster fail with:

```text
featureFlags.enableCpuStartupBoost needs admissionregistration.k8s.io/v1 ValidatingAdmissionPolicy (Kubernetes 1.30 or newer) to fence the operator's pod patch
```

Set `featureFlags.enableCpuStartupBoost` to `false` to upgrade. The boost
itself needs Kubernetes 1.33 or later.

The chart installs a copy of the policy and its binding,
`thoras-operator-startup-boost-marker-hook`, as a pre-install and pre-upgrade
hook. Helm doesn't delete hook resources, so it stays after you turn the flag
off or uninstall the chart. Without the operator's `patch` grant it has no
effect. A pod patch must pass both copies, so after an upgrade that skips hooks
the hook copy still holds the previous chart's rules: remove it then too. To
remove it:

```bash
kubectl delete validatingadmissionpolicybinding thoras-operator-startup-boost-marker-hook
kubectl delete validatingadmissionpolicy thoras-operator-startup-boost-marker-hook
```

## Rolling back below grouping rules

The `ClusterAIScaleGrouping` CRD ships as a chart template. Rolling back to a
chart version without it deletes the CRD, every grouping rule, and through
their owner references every group AIScaleTarget. Save your rules with
`kubectl get clusteraiscalegroupings -o yaml` before rolling back, and apply
them again after upgrading. Recreated groups start without their earlier
history.

## Scaling pause state during upgrades

Scaling pause state is now owned by the API server rather than the chart. Upgrades
preserve the existing `thoras-operator-system-config` ConfigMap and its pause
value. Fresh installations start unpaused; the API server creates the ConfigMap
when the pause state is first changed.

A Helm `pre-install,pre-upgrade` hook, mapped to an Argo CD `PreSync` hook,
migrates existing installations before resources are applied or pruned. It only
patches metadata, retaining the ConfigMap and removing Argo CD tracking metadata.
It does not change `system-config.yaml`. If migration fails, resolve the hook
failure and retry the upgrade; do not force ownership of the pause field.

The hook uses the configured operator image, registry credentials, hook scheduling,
and network policy settings. It needs permission to create its namespaced hook
resources and to patch this ConfigMap. With Argo CD label tracking, set
`thorasOperator.pauseStateMigration.argocdInstanceLabelKey` to the value of
`application.instanceLabelKey` in `argocd-cm` if it differs from
`app.kubernetes.io/instance`.

The hook preserves the existing ConfigMap during the first Helm upgrade or Argo
CD sync that removes the old manifest. If hooks are skipped and that operation
deletes or prunes removed resources, preserve the live object first:

```bash
kubectl -n thoras annotate configmap thoras-operator-system-config \
  helm.sh/resource-policy=keep \
  argocd.argoproj.io/sync-options=Prune=false --overwrite
```

For Argo CD, also remove its tracking annotation and instance label from the
ConfigMap before syncing. Substitute the configured label key when using custom
label tracking:

```bash
kubectl -n thoras annotate configmap thoras-operator-system-config \
  argocd.argoproj.io/tracking-id-
kubectl -n thoras label configmap thoras-operator-system-config \
  app.kubernetes.io/instance-
```

These manual steps apply to existing ConfigMaps when skipping the migration
hook during removal or pruning. Substitute the release namespace for `thoras`.
Plain `helm template` emits no pause ConfigMap; applying its output without
pruning does not reset the pause value.

Older charts still declare `scaling-paused: false`. Restoring that older manifest
can fail when Helm attempts to manage the runtime ConfigMap again.

The runtime ConfigMap is retained across uninstall/reinstall; explicitly remove
it if a clean installation must start unpaused.

## `recreate_resources` values are validated

The AIScaleTarget and ClusterAIScaleTemplate CRDs now accept only `memory` and
`cpu` in `vertical.update_policy.recreate_resources`. Any other value, such as
`Memory`, never matched a resource, so pods were never recreated for any
resource and nothing reported the mistake.

After the upgrade, a create or update that sets another value is rejected with
`Unsupported value`. This includes the AIScaleTargets a ClusterAIScaleTemplate
creates: a template that holds another value stops creating them for new or
re-created workloads, and its `Ready` condition reports the error.

Objects already stored with another value are not touched. With CRD validation
ratcheting, writes that leave the list unchanged still succeed. Ratcheting is on
by default from Kubernetes 1.30 and cannot be turned off from 1.33. Without it
(Kubernetes 1.29 and earlier, or 1.30 to 1.32 with the
`CRDValidationRatcheting` feature gate off), updates to such an object's spec or
metadata fail until the value is fixed, including the finalizer removal that
completes its deletion.

Fix the value to `memory` or `cpu` before or after upgrading. Rolling back to
the previous chart restores the old CRD.

To find affected objects:

```bash
kubectl get aiscaletargets,clusteraiscaletemplates -A -o json \
  | jq -r '.items[]
    | . as $o
    | ($o.spec.vertical.update_policy.recreate_resources // $o.spec.template.vertical.update_policy.recreate_resources // []) as $list
    | select($list | any(. != "memory" and . != "cpu"))
    | [$o.kind, ($o.metadata.namespace // "-"), $o.metadata.name, ($list | join(","))] | @tsv'
```

## Uninstalling when you use ClusterAIScaleTemplates

With operator 4.137.0 and earlier, `helm uninstall` hangs if the cluster has
any ClusterAIScaleTemplate. The pre-delete hook cleans up AIScaleTargets but not
templates. Helm then deletes the templates' CRD after the operator is gone, and
nothing is left to remove the templates' `thoras.ai/template-managed-ast-cleanup`
finalizer. The uninstall waits until its timeout, and the CRDs stay behind.
Later operator versions delete templates first, while the operator still runs.

On those versions, delete the templates before you uninstall. The `&&` runs
the uninstall only if every template is gone, because the operator has to be
running to remove their finalizer:

```sh
kubectl delete clusteraiscaletemplates --all --wait=true --timeout=5m \
  && helm uninstall <release-name> -n <namespace> --timeout 12m
```

`--timeout 12m` covers the pre-delete hook, which can run for up to 10
minutes when the operator can't process finalizers, plus the time before the
hook job starts. Helm's default of 5 minutes can end the uninstall while the
hook is still cleaning up; run it again if that happens. On chart 5.8.x and
earlier, the timed-out uninstall leaves the hook job behind, and the retry
fails creating it again. Delete the job first:

```sh
kubectl delete job thoras-pre-delete-hook -n <namespace> --ignore-not-found
```

If an uninstall is already stuck, remove the finalizer from each template:

```sh
for t in $(kubectl get clusteraiscaletemplates -o name); do
  kubectl patch "$t" --type merge -p '{"metadata":{"finalizers":null}}'
done
```

If it is stuck on AIScaleTargets instead (for example one created while the
uninstall ran), remove theirs:

```sh
kubectl get aiscaletargets -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' |
  while read -r ns name; do
    kubectl patch aiscaletarget "$name" -n "$ns" --type merge -p '{"metadata":{"finalizers":null}}'
  done
```

This skips the operator's cleanup for those AIScaleTargets, so workloads it
had resized keep their current requests.

## To 5.x

All users should read the following [Changes Overview](#changes-overview).

Users with a Thoras deployment that matches any of the following should also
work through the matching section in [Breaking Changes](#breaking-changes).

- [Uses a hand-rolled oauth2-proxy sidecar](#migrating-from-the-standalone-oauth2-proxy-sidecar)
- [Has externally managed authentication in front of the dashboard](#externally-managed-auth)
- [`featureFlags.enableSimpleAuthSecret`](#feature-flag-deprecation)


### Changes Overview

#### Dashboard Auth Enabled by Default

Chart 5.0.0 adds authentication to the Thoras dashboard by default.
Sign in with:

- **Username**: `thoras` (`thorasDashboard.auth.htpasswd.username`)
- **Password**: seeded by config-controller into the
  `thoras-config-controller` Secret. Substitute your release namespace
  for `thoras` if you installed elsewhere:

  ```
  kubectl get secret thoras-config-controller -n thoras \
    -o jsonpath='{.data.dashboard-auth-password}' | base64 -d
  ```

  The Secret appears once config-controller has finished its first
  reconcile. On a fresh install the dashboard pod briefly reports
  `CreateContainerConfigError` until then.

The password is generated on first install. To provide a
known value instead, set `thorasDashboard.auth.htpasswd.password` or
`thorasDashboard.auth.htpasswd.existingSecret`
To front the dashboard with your
own auth instead, see [Externally Managed Auth](#externally-managed-auth).

#### In Cluster Secret Seeding and Update Monitoring

5.x moves secret seeding out of the chart and into a new Thoras service: config-controller.
If you leveraged the Charts secret seeding (default behavior) upgrading to 5.x will automatically
migrate the existing seeded secrets in cluster, no intervention needed.

Upgrading from 4.x renders the pre-5.0 `api-client-secret` and `thoras-timescale-password`
Secrets again so config-controller can migrate them. The migration is complete when
`thoras-config-controller` carries the keys: `timescale-password` and `timescale-dsn` for the
bundled database, and `api-client-secret` when the API client is enabled and its value is neither
pinned in values nor supplied by your own Secret (those two never go through the managed Secret):

```sh
kubectl -n thoras get secret thoras-config-controller -o json | jq -r '.data | keys[]'
```

With Argo CD or `helm template` the chart cannot see the cluster, so it cannot tell that a
migration is pending, and it renders the pre-5.0 Secrets with fresh random values on every
render. `featureFlags.enableLegacySecretSeeding` therefore stays `true` by default through 5.x,
so the migration source is never pruned, and the live values must not be overwritten before
config-controller has read them:

- Argo CD: add `ignoreDifferences` entries for `/data` on both Secrets and
  `RespectIgnoreDifferences=true` to the Application's `syncOptions` before the upgrade (see the
  README's ArgoCD section), and keep them until the flag is `false`.
- `helm template` pipelines: apply the rendered `api-client-secret` and
  `thoras-timescale-password` only when they do not already exist.

Once the keys are in `thoras-config-controller`, the rendered values no longer matter: nothing
reads the pre-5.0 Secrets.

Once `thoras-config-controller` carries the migrated keys, set the flag to `false`. On
`helm upgrade` the chart then renders the Secrets only while a migration is pending; with
Argo CD or `helm template` it stops rendering them, so confirm the keys first. An existing
5.x install that has already migrated keeps its credentials either way; the old Secrets stay
on the cluster, unused, and can be deleted. The default flips in 6.0, when the templates are
removed.

#### Rotating the generated credentials after upgrading

Helm keeps the values of rendered Secrets in its release history, and the pre-5.0 Secrets stay
on the cluster after migration. An install that used the chart's default seeding before 5.x
therefore still has its generated API client secret and database password in earlier release
revisions, until Helm's history limit (10 revisions by default) prunes them, and in those
Secrets. Rotate both once the upgrade is healthy. config-controller restarts the workloads that
use each value, so no manual rollout is needed.

**API client secret** (`apiClientSecret.enabled`, with no pinned or external value): delete the
pre-5.0 Secret, then remove the key from the managed Secret. config-controller seeds a new value
on its next tick, within about 30 seconds.

```sh
kubectl -n thoras delete secret api-client-secret
kubectl -n thoras patch secret thoras-config-controller --type=json \
  -p='[{"op":"remove","path":"/data/api-client-secret"}]'
```

**Database password** (bundled TimescaleDB): set a new password on the database, then store it
and the DSN that embeds it in the managed Secret. The two keys must change together, and the
database must accept the new password before the Secret changes.

Changing these keys restarts `metrics-collector`, which runs the database. With
`metricsCollector.persistence.enabled: false` (the default) the database lives on an `emptyDir`,
so that restart deletes the stored metrics, as any restart of that pod does. If you need them,
take a backup first and restore it after the rotation; turning persistence on for an existing
install does not carry the `emptyDir` data over.

```sh
kubectl -n thoras exec deploy/metrics-collector -c timescaledb -- \
  pg_dump -U postgres -h localhost -Fc thoras > thoras-metrics.dump
```

Restore it with `pg_restore` between `SELECT timescaledb_pre_restore();` and
`SELECT timescaledb_post_restore();`, as the TimescaleDB backup documentation describes.

Run the rotation as one script, so the Secret changes only after the database accepted the new
password. Both values travel on stdin: the password never appears in a process argument, locally
or in the exec request that API audit logs record.

```sh
set -e
NEW_PASSWORD=$(openssl rand -hex 16)

kubectl -n thoras exec -i deploy/metrics-collector -c timescaledb -- \
  psql -U postgres -h localhost -q -v ON_ERROR_STOP=1 <<SQL
ALTER ROLE postgres PASSWORD '${NEW_PASSWORD}';
SQL

kubectl -n thoras patch secret thoras-config-controller --type=merge --patch-file /dev/stdin <<JSON
{"stringData":{"timescale-password":"${NEW_PASSWORD}","timescale-dsn":"postgres://postgres:${NEW_PASSWORD}@timescale:5432"}}
JSON
```

If the patch fails after the database update succeeded, run the patch again with the same
`NEW_PASSWORD`; the database already has it. Use your own values for the host and port in the DSN
if `metricsCollector.timescale.name` or `containerPort` is customised. The pre-5.0
`thoras-timescale-password` Secret keeps the old value; nothing reads it, and you can delete it.

Pinned values (`apiClientSecret.secret`) and externally managed Secrets rotate as described in
the README under "Rotating secrets".

If you leverage any of the chart's [Externally Managed Auth](#externally-managed-auth) options,
config-controller will handle a rolling restart of any Thoras workloads that depend on the secrets when a change is detected.

### Breaking Changes

#### Externally Managed Auth

If you already terminate authentication at the ingress or gateway (a
custom SSO sidecar, edge-level auth plugin, service-mesh policy, ...),
disable the chart's built-in oauth2-proxy sidecar:

```yaml
thorasDashboard:
  auth:
    enabled: false
```

**In-cluster exposure warning.** With `auth.enabled: false`, the
dashboard's nginx binds `thorasDashboard.containerPort` on all
interfaces, meaning any workload in the cluster that can reach the `thoras-dashboard` Service
can access part of the Thoras API without authentication.
Use `thorasDashboard.ingressSources` to limit which sources can reach that port
(see NetworkPolicy in the chart README).

#### Migrating from the standalone oauth2-proxy sidecar

Customers who previously ran their own oauth2-proxy as
`thorasDashboard.extraContainers` and retargeted the Service at port `4180`
can migrate onto the chart-shipped sidecar without touching the IdP app
registration or the existing `oauth2-proxy-secrets` Secret:

**Delete** from `values.yaml`, noting your existing oauth2-proxy `--` arg
values for the next step:

```yaml
thorasDashboard:
  service:
    targetPort: 4180        # remove
  extraContainers:          # remove the entire oauth2-proxy container
    - name: oauth2-proxy
      # ...
```

**Add** — substitute the values you noted above into the corresponding
`thorasDashboard.auth.oidc` fields:

```yaml
thorasDashboard:
  auth:
    mode: oidc
    oidc:
      issuerURL: <your existing --oidc-issuer-url flag value>
      redirectURL: https://thoras.example.com/oauth2/callback
      emailDomains: [example.com]
      existingSecret:
        secretName: oauth2-proxy-secrets
```

The chart reuses the existing `oauth2-proxy-secrets` Secret as-is (default
key names: `client-id`, `client-secret`, `cookie-secret`). The Service goes
back to targeting `containerPort` (now owned by the chart's sidecar), so
drop any `service.targetPort` override.

#### Feature flag deprecation

`featureFlags.enableSimpleAuthSecret` is deprecated. Rename it to
`apiClientSecret.enabled` in your `values.yaml`. The legacy field still
works as an alias but will be removed in a future major release.
Setting both to conflicting values will cause the helm chart to fail.
