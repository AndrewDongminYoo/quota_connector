# Provider Status Feed Survey

## Scope

This note records what both providers' public status feeds carry, measured during the 2026-09-03 Codex outage while that outage was still open.
It exists because the measurement is perishable: an incident moves to resolved and its components return to operational, and the timing evidence below cannot be re-obtained afterwards.

It is a survey, not a decision. Nothing here has been built.

## The question it answers

`docs/notes/2026-09-04-codex-usage-endpoint-outage.md` records that a provider going dark was silent: the connector recorded five consecutive failures and nothing attributed them.
Diagnosing that outage by hand took about thirty minutes of running the App Server handshake directly.

The question is whether a public status feed would have said the same thing sooner, and the answer is measured rather than assumed.

## The timing

| Event                                      | Time (KST)       |
| ------------------------------------------ | ---------------- |
| Last successful Codex capture              | 2026-09-03 23:43 |
| First `app_server_rate_limits_read_failed` | 2026-09-03 23:48 |
| OpenAI publishes the incident              | 2026-09-03 23:58 |

The incident is `01M1KWEDH417T2CF44YYHZDFCR`, named "Elevated errors across ChatGPT and Codex", impact `minor`, still `monitoring` when this was written.

Ten minutes after the first failure, the provider named the cause. That is the whole argument for collecting the feed.

## Both providers were degraded at once

Read at 2026-09-04 00:22 KST:

| Provider | Page indicator | Description                |
| -------- | -------------- | -------------------------- |
| OpenAI   | `minor`        | Partial System Degradation |
| Claude   | `minor`        | Minor Service Outage       |

That simultaneity is worth recording on its own, because it is the kind of night where a local diagnosis looks plausible and is wrong twice over.

## The feeds are component-level, so a filter is possible

Both speak the Statuspage v2 shape, so one adapter covers both.
Correction, 2026-09-04: only Claude's is Atlassian's implementation; OpenAI's omits `page` from `components.json`, answers 404 to `incidents/unresolved.json`, and drops nine components from `summary.json`, so the endpoints are not interchangeable. `docs/specs/2026-09-04-provider-status-capture.md` records the measurement.

OpenAI reported 20 of 34 components degraded, including the ones this project depends on: `Codex API`, `CLI`, `Codex Web`, and `Codex in ChatGPT Desktop`.
Claude reported 4 of 6 in partial outage: `claude.ai`, `Claude API (api.anthropic.com)`, `Claude Code`, and `Claude Cowork`.

A collector can therefore watch the two or three components that matter instead of the page-wide indicator, which would otherwise fire on every unrelated degradation.

## Endpoints and what a poll costs

```log
https://status.openai.com/api/v2/{status,components,incidents}.json
https://status.claude.com/api/v2/{status,components,incidents}.json
```

| Payload           |  OpenAI | Claude |
| ----------------- | ------: | -----: |
| `status.json`     |   206 B |  210 B |
| `components.json` |  7.1 KB | 2.1 KB |
| `incidents.json`  | 36.9 KB |      — |

`status.json` alone is 200 bytes and answers "is anything wrong"; `components.json` is the smallest payload that answers "is the part I depend on wrong".

**`status.anthropic.com` redirects.** It answers 301 to `https://status.claude.com/...`, and a client that does not follow redirects receives Cloudflare's HTML and will parse it as JSON. That happened once while writing this note.

## What it would change in the product

The client currently renders `Capture failing: app_server_rate_limits_read_failed`, which is an internal category name and means nothing to a person.
With the feed alongside it, the same card can say the provider is reporting elevated errors on the component this connector reads, which turns a failure into an attribution.

## The scope line it crosses

Every spec so far lists network calls as a non-goal, and `README.md` says the milestone does not call provider or relay APIs.
Polling a status page would be this connector's first outbound request, so it needs the same kind of explicit approval the iCloud export did.

The privacy contract is not affected. These are anonymous GETs of public pages that carry nothing about the operator, no credential, and no identifier; what changes is the no-network line alone.
