---
# helm-l2kyls7g
title: "Take CA bundle fixes in TimescaleDB by copying a newer upstream tag"
status: accepted
type: decision
tags:
    - chart
    - timescaledb
    - security
    - image
    - bundled-database
created_at: 2026-12-03T21:12:22Z
updated_at: 2026-12-03T22:04:22Z
decided_at: 2026-12-03
refs:
    - "linear:THO-389"
    - "code:charts/thoras/values.yaml"
    - "code:charts/thoras-console/values.yaml"
---

## Context
- Both charts run `timescaledb`, a copy of upstream `timescale/timescaledb` in our registry, unchanged.
- The image's CA bundle comes from Alpine as it was when upstream built the tag.
- `2.28.2-pg16` was built on 2026-06-30 and still trusts `emSign ECC Root CA - G3`, which Mozilla and Chrome distrusted in October 2026.
- Alpine dropped that root in `ca-certificates` 20261020-r0, on 3.22 and later.

## Decision
- Both charts move to upstream `2.28.5-pg16`, a patch release on the same minor line, rebuilt by upstream on 2026-11-23.
- `imageTag` and `extensionVersion` move together.
- A system CA bundle fix in this image is taken by copying a newer upstream tag, not by building our own image.

## Options considered
- A thin image on upstream that runs `apk upgrade ca-certificates`. Rejected: we would own its rebuilds and drift from upstream digests.
- A newer minor line such as 2.32. Rejected for this fix: it changes the extension more than the CA problem needs.

## Consequences
- A new upstream tag must be checked for the bad root before it is copied; the check is in THO-389.
- A fix that upstream has not rebuilt for waits on upstream, or needs the thin image after all.
- The Go services run `ALTER EXTENSION` to 2.28.5 on their first start after the new database is running. A service that starts while the old database still serves logs a warning and leaves the extension at 2.28.2 until its next restart.
- With persistence on, a rollback to the 2.28.2 image after that upgrade leaves the catalog at 2.28.5 with no matching library, so connections to the Thoras databases fail. The Go services skip downgrades, so it does not heal. Roll forward instead.
- `helm upgrade --reuse-values` keeps the old chart defaults, so such installs stay on 2.28.2 until both values are set or `--reset-then-reuse-values` is used.

## Provenance
Stated:
- THO-389, upstream Docker Hub tag dates and the Alpine `ca-certificates` fix version.
- Upstream `2.28.5-pg16` ships `ca-certificates-bundle-20261020-r0` and neither distrusted root, per the THO-389 check.
- Upstream `2.28.2-pg16` ships `20260611-r0` and both roots, per the same check.

Inferred: the `ALTER EXTENSION` ordering and rollback behaviour, from platform `go/cmd/database.go`.
