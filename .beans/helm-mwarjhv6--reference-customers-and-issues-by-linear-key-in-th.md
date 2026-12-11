---
# helm-mwarjhv6
title: Reference customers and issues by Linear key in this public repo
status: accepted
type: decision
tags:
    - process
    - agents
decided_at: 2026-12-10
refs:
    - linear:THO-402
    - doc:AGENTS.md
    - code:.coderabbit.yaml
created_at: 2026-12-11T06:50:45Z
updated_at: 2026-12-11T06:50:45Z
---

## Context
This repo is public. Commits, branch names, PR text, review replies, comments, fixtures, docs and beans can be read by anyone, and a pushed commit stays in forks and caches after a history rewrite.

## Decision
- Text here references customer context by its Linear issue key (`THO-123`); a bean carries it as a `linear:THO-123` ref. It does not name customers, prospects or trials, or give their cluster details.
- Fixtures and examples use `example.com` and made-up names.
- Internal discussion stays in Linear, Notion or `thoras-ai/platform`. A bean here records the chart's design for a reader who has only this repo.
- Branches are named `tho-<N>-<slug>`, commit subjects end with `(THO-N)`, and the PR body starts with `Closes THO-N` or `Part of THO-N`, replacing the `thoras-ai/platform` issue numbers.
- CodeRabbit flags these in files through the `**` path instructions, and in PR text, commit messages and the branch name through a custom pre-merge check in `warning` mode, which reports without blocking the merge.

## Options considered
- Linking the Linear issue: rejected, the URL carries the issue title, which can name the customer.
- Keeping `thoras-ai/platform` issue numbers: rejected, work is tracked in Linear.
- The pre-merge check in `error` mode: not chosen. It would block a merge on a finding that needs a reviewer's judgement, since the check has no list of customer names.

## Consequences
- Customer context in this repo is a Linear key; reading it needs Linear access.
- The CodeRabbit rule describes the class of name instead of listing customers, so a name with no context saying it is a customer can pass. The pre-push read in `AGENTS.md` is the other guard.
- CodeRabbit's comments, summaries and walkthroughs point to a finding without repeating it (`tone_instructions`), since they are public too.
- The pre-merge check in `warning` mode does not stop CodeRabbit's own approval of a low-risk PR.

## Provenance
Stated: THO-402 asks for the rule in `AGENTS.md` and the CodeRabbit config, with Linear keys in place of customer names.
Inferred: the `warning` mode choice and the vendor and placeholder exemptions, from the check having no list of names.
