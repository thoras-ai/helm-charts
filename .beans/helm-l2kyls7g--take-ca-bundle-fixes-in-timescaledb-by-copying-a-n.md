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
updated_at: 2026-12-03T21:12:22Z
decided_at: 2026-12-03
refs:
    - "linear:THO-389"
    - "code:charts/thoras/values.yaml"
    - "code:charts/thoras-console/values.yaml"
    - "doc:thoras-ai/platform/docs/security-tasks.md"
---

## Context
- Both charts run `timescaledb`, a copy of upstream `timescale/timescaledb` in our registry, unchanged.
- The image's CA bundle comes from Alpine as it was when upstream built the tag.
- `2.28.2-pg16` was built on 2026-06-30 and still trusts `emSign ECC Root CA - G3`, which Mozilla and Chrome distrusted in October 2026.
- Alpine dropped that root in `ca-certificates` 20261020-r0, on 3.22 and later.

## Decision
- Both charts move to upstream `2.28.5-pg16`, a patch release on the same minor line, rebuilt by upstream on 2026-11-23.
- `imageTag` and `extensionVersion` move together, as before.
- A system CA bundle fix in this image is taken by copying a newer upstream tag, not by building our own image.

## Options considered
- A thin image on upstream that runs `apk upgrade ca-certificates`. Rejected: we would own its rebuilds and drift from upstream digests.
- A newer minor line such as 2.32. Rejected for this fix: it changes the extension more than the CA problem needs.

## Consequences
- A new upstream tag must be checked for the bad root before it is copied; the check is in THO-389.
- A fix that upstream has not rebuilt for waits on upstream, or needs the thin image after all.
- `ALTER EXTENSION` takes existing databases to 2.28.5 when the Go services start.
- A rollback to a 2.28.2 image after that leaves the catalog at 2.28.5 with no matching library, so the bundled database fails to start. Roll forward instead.

## Provenance
Stated: THO-389, upstream Docker Hub tag dates, the Alpine `ca-certificates` fix version.
Inferred: that the 2026-11-23 rebuild carries the fixed Alpine package; THO-389's check confirms it before release.
