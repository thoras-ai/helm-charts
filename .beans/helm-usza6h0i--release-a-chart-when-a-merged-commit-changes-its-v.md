---
# helm-usza6h0i
title: "Release a chart when a merged commit changes its version line, or publish a new chart's first version"
status: accepted
type: decision
tags:
    - chart
    - release
    - ci
    - versioning
    - gpu
decided_at: 2026-12-19
refs:
    - "pr:thoras-ai/helm-charts#924"
    - "pr:thoras-ai/helm-charts#955"
    - "doc:AGENTS.md"
    - "pr:thoras-ai/helm-charts#1056"
    - "linear:THO-891"
    - "code:.github/workflows/release.yml"
supersedes:
    - helm-zg742gjj
created_at: 2026-12-19T08:09:27Z
updated_at: 2026-12-19T08:09:27Z
---

## Context
`release.yml` runs on every push to `main`. `helm-zg742gjj` released a chart only when the merged commit changes its `version:` line, with each chart listed explicitly. `thoras-gpu-collector` was added at 0.1.0 (#1056, THO-891) without an entry in `release.yml`, so nothing published it. The release PR that first ships it leaves its version line at 0.1.0, so the version-line rule alone would never publish it.

## Decision
- A chart releases when the diff of the merge commit against its first parent changes that chart's `version:` line. Other edits to `Chart.yaml` release nothing. Bumps live in dedicated release PRs.
- On `main`, `thoras-gpu-collector` also releases whenever no `thoras-gpu-collector-<version>` tag exists on origin for the version in its `Chart.yaml`. That publishes 0.1.0 from the release PR that adds it to `release.yml`. Once a version's tag exists, only a version-line change releases the collector again; a version whose release failed or whose tag was deleted publishes on the next push.
- Charts are listed explicitly in the workflow and packaged with `skip_packaging`, so only moved charts publish (#924).
- If `thoras` releases and `thorasVersion` moved in that commit, or `thoras-gpu-collector` releases, the release stops unless platform's "Release on tag" run succeeded for that version. For the collector it checks the chart's own `thorasVersion`, moved or not, because that is the worker image the published chart pulls. An unreachable GitHub API also blocks (#955).
- Release notes dispatch only on a `thoras` bump; the platform generator reads `thoras-<version>` tags and `thorasVersion` (#924).
- App versions are platform tags and chart versions are separate numbers.
- A bad release is pulled by removing its entry from `index.yaml` on `gh-pages`.

## Options considered
- Releasing the collector at 0.1.1 so its version line moves: rejected, because it skips a version that was never published.
- Publishing 0.1.0 by hand with `cr upload`: rejected, because it bypasses the image check and leaves `release.yml` unable to release the chart.
- Applying the missing-tag rule to every chart: rejected; `thoras` and `thoras-console` have a tag for every version, so it would change nothing for them and widen a rule that is meant to stay narrow.
- The options `helm-zg742gjj` rejected (dropping `skip_packaging`, a tagged chart-releaser) still stand for the reasons it gives.

## Consequences
- Detection compares only the tip commit with its parent, so a bump reaches `main` only through a PR (AGENTS.md).
- If a collector release fails before chart-releaser uploads it, every later push to `main` retries it, and fails at the image check while the platform release is missing. `skip_existing` keeps re-runs safe.
- If chart-releaser creates the `thoras-gpu-collector-<version>` release but its `.tgz` upload or the `gh-pages` index push fails, the tag exists, so later pushes skip the collector and `index.yaml` lacks that version. To recover, delete that release and its tag, then re-run the release workflow on `main`.
- The tag check asks origin (`git ls-remote`), so it doesn't depend on the checkout's tags, and an error listing tags fails the release rather than republishing.
- A `workflow_dispatch` run from another branch never takes the missing-tag path.
- A console-only release is not image-checked.
- A new chart needs a detection check and a `helm package` line.

## Provenance
Stated: `release.yml` and AGENTS.md in the PR that adds this bean, and `helm-zg742gjj` for the rules carried over.
Inferred: nothing material.
