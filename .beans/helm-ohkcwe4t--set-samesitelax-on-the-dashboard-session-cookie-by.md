---
# helm-ohkcwe4t
title: Set SameSite=Lax on the dashboard session cookie by default
status: accepted
type: decision
tags:
    - chart
    - auth
    - dashboard
    - csrf
decided_at: 2026-12-09
refs:
    - code:charts/thoras/templates/_config-data.tpl
    - doc:https://oauth2-proxy.github.io/oauth2-proxy/configuration/overview
created_at: 2026-12-09T21:49:54Z
updated_at: 2026-12-09T21:49:54Z
---

## Context
A September 2026 pentest raised an informational finding: the dashboard has no application-level CSRF controls. The oauth2-proxy sidecar set no SameSite attribute on the `_oauth2_proxy` session cookie, so protection depended on each browser's default (Chrome treats a missing attribute as Lax; other browsers differ).

## Decision
- The chart sets `cookie_samesite` in the oauth2-proxy config for both `htpasswd` and `oidc` modes, from `thorasDashboard.auth.cookieSameSite`, defaulting to `lax`.
- Accepted values are oauth2-proxy's: `lax`, `strict`, `none`, or `""` (omit the attribute). Anything else fails at render, as does `none` without `cookieSecure: true`, since browsers drop SameSite=None cookies that aren't Secure.
- When the key is missing from stored values (`helm upgrade --reuse-values`), the template falls back to `lax`.

## Options considered
- `strict`: blocks the cookie on every cross-site navigation. The OIDC callback from the IdP is a cross-site top-level navigation, so it can break sign-in, and links into the dashboard from elsewhere would land on the sign-in page.
- Leave it unset: keeps behaviour browser-dependent, which is what the finding was about.
- CSRF tokens in the dashboard: larger change across the dashboard and api-server; SameSite=Lax covers cross-site POSTs, which is the practical risk here.

## Consequences
- Cross-site POST, PUT, PATCH and DELETE requests no longer carry the session cookie in any browser that honours SameSite.
- Cross-site top-level GET navigations still carry it, so the dashboard must not change state on GET.
- Deployments that embed the dashboard cross-site (iframe) need `none` with `cookieSecure: true`.
