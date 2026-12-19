# Provider Status Capture

## Status

Approved on 2026-09-04, after the Codex capture outage of 2026-09-03 went unattributed for half an hour.

This spec is the connector's first outbound network request, and it received the same explicit approval the iCloud export did.
The approval covers two anonymous GETs of public status pages every five minutes and nothing beyond them.

## The scope line this crosses

`AGENTS.md` defers network calls until a separately approved task requires them, and `README.md` says the connector "still makes no network call of its own".
Polling a status page ends that, so `README.md` has to name the hosts it contacts and what the request carries.

The privacy contract is untouched.
The request carries no credential, no cookie, no identifier, and no header beyond what `dart:io` sends on every request; nothing about this installation reaches either host.
The stored rows hold provider-published component names and statuses, which are public.

## Goal

When a provider's capture fails, say whether the provider is reporting a problem on the part this connector depends on.

`docs/notes/2026-09-04-provider-status-feed-survey.md` measured the argument: the provider named the cause ten minutes after the first failed capture, while diagnosing it by hand took thirty.
`docs/notes/2026-09-04-codex-usage-endpoint-outage.md` records what the client rendered during those thirty minutes, which was an internal error category and nothing a person could act on.

## Endpoint

Poll `https://status.openai.com/api/v2/components.json` and `https://status.claude.com/api/v2/components.json`.

Both are Statuspage v2 shapes, but only Claude's is Atlassian's implementation, and the difference decides which endpoint is safe to depend on.
Measured on 2026-09-04 after both incidents resolved:

| Endpoint                    | OpenAI                                             | Claude                        |
| --------------------------- | -------------------------------------------------- | ----------------------------- |
| `components.json`           | 34 components, no `page` key                       | 6 components                  |
| `summary.json`              | 25 components, no `incidents` key; drops `CLI`     | components, incidents, status |
| `incidents/unresolved.json` | 404 with an HTML body                              | 157 B                         |
| `incidents.json`            | 37 KB, every incident's `components` list is empty | 190 KB                        |

`components.json` is the one endpoint that carries every watched component on both providers, and it is the one the survey saw flagged during the outage.
OpenAI's `summary.json` omits `CLI`, its `incidents.json` links no incident to a component, and its `updated_at` on every component reads 2026-07-09 regardless of status, so nothing there but `name` and `status` is trusted.

Incident titles are the readable half of an attribution and they are still out of scope: OpenAI publishes them only in a 37 KB feed that cannot be filtered to a component, and a five-minute poll earns a small payload.

`status.anthropic.com` answers 301 to `status.claude.com`.
The connector uses the `status.claude.com` host directly, and `HttpClient` follows redirects by default, which was verified against the old host on 2026-09-04.

## Watched components

Only the components this connector's captures depend on are stored, matched by exact `name`:

| Provider | Component                        | Why                                         |
| -------- | -------------------------------- | ------------------------------------------- |
| `codex`  | `Codex API`                      | The App Server reads rate limits through it |
| `codex`  | `CLI`                            | The App Server is the CLI                   |
| `claude` | `Claude Code`                    | The status line is written by it            |
| `claude` | `Claude API (api.anthropic.com)` | Claude Code talks to it                     |

The page-wide `indicator` is not stored.
The survey found 20 of 34 OpenAI components degraded at once, and a page-wide signal would fire on every degradation of a product this connector never touches.

Matching by name rather than by `id` is deliberate: the names are what the status page displays and what a person would search for, and an `id` is opaque on both providers.
A watched name missing from the response is recorded as a degraded poll rather than dropped, so a rename is visible instead of silent.

## Request

`dart:io`'s `HttpClient`, with no new dependency.

Each provider is fetched with a 5-second connection timeout and a 10-second overall deadline, and the two fetches run in the same command invocation.
A failure on one provider does not prevent the other from being recorded.

There is no retry inside a run.
The next scheduled run five minutes later is the retry, and a failed poll is recorded under its category so the pattern of failures can be read later, which is how the Codex version probe was handled rather than given a retry.

The `status` value of a component is stored as the string the provider sent.
Statuspage documents `operational`, `degraded_performance`, `partial_outage`, `major_outage`, and `under_maintenance`; an unlisted value is stored unchanged rather than rejected, because a new status is information and a parse failure would discard the poll that carried it.

## Storage

Two tables in the existing database, following the Codex capture pair:

```sql
CREATE TABLE IF NOT EXISTS provider_status_poll_attempts (
  provider TEXT NOT NULL,
  observed_at_ms INTEGER NOT NULL,
  status TEXT NOT NULL
    CHECK (status IN ('complete', 'degraded', 'failed')),
  error_category TEXT,
  PRIMARY KEY (provider, observed_at_ms),
  CHECK (
    (status = 'complete' AND error_category IS NULL)
    OR (status IN ('degraded', 'failed') AND error_category IS NOT NULL)
  )
);

CREATE TABLE IF NOT EXISTS provider_status_component_snapshots (
  provider TEXT NOT NULL,
  observed_at_ms INTEGER NOT NULL,
  component_name TEXT NOT NULL,
  component_status TEXT NOT NULL,
  PRIMARY KEY (provider, observed_at_ms, component_name)
);
```

`provider` is `codex` or `claude`, the same values the quota tables use, so a reader joins on the provider it already knows rather than on a page name.

The `complete` invariant is enforced in the store, in the `CHECK` constraint, and in the reader, exactly as it is for Codex captures, and a change to the status set moves all three together.

A `degraded` poll stores every watched component it found under `watched_component_missing`.
A `failed` poll stores an attempt row alone, under one of:

| Category                  | Cause                                                                                                        |
| ------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `status_feed_unreachable` | Connection failure or either timeout                                                                         |
| `status_feed_http_error`  | A response other than 200                                                                                    |
| `status_feed_malformed`   | A body that is not JSON, or JSON without a `components` list of objects carrying `name` and `status` strings |

The category is stored and the message is not, matching the capture tables.

No retention is added, matching the other tables.
Two attempt rows and at most four component rows per five minutes is under 2,000 rows a day.

The attempt row and the component rows are written in one transaction.

`SqliteLatestQuotaReader` gains a guard for both tables, as every added table must.

## Command

```sh
quota_connector capture-provider-status --json --database <absolute path>
```

The options are those of `capture-codex-rate-limits`: one required absolute database path and nothing else.

Standard output carries one acknowledgement naming both providers' poll status, and the exit code is 0 when both polls completed and 1 otherwise.

Scheduling is a README instruction, as it is for the other three jobs: a fourth LaunchAgent at 300 seconds, so that a status poll lands beside each capture.

## The document

`schemaVersion` becomes 2.
Each provider entry gains a `service` field:

```json
{
  "provider": "codex",
  "observedAt": "2026-09-03T14:48:00.000Z",
  "capture": {
    "status": "failed",
    "error": "app_server_rate_limits_read_failed"
  },
  "service": {
    "observedAt": "2026-09-03T14:50:00.000Z",
    "poll": { "status": "complete", "error": null },
    "components": [
      { "name": "Codex API", "status": "degraded_performance" },
      { "name": "CLI", "status": "degraded_performance" }
    ]
  },
  "windows": []
}
```

`service` is null for a provider whose database holds no status tables, so a database that has never run the poll exports exactly as it does today apart from the version.

`service.observedAt` is the latest poll's time and is independent of the provider's `observedAt`, because the two jobs run on separate schedules and a client must be able to say the status is stale while the numbers are current.

`poll` has the shape of `capture`, so the client reads one health object in two places.
`components` holds whatever the latest poll stored, which is empty for a failed poll.

This is a breaking change by construction: the client refuses a version it does not know, so the reader bump and the client bump land in one commit, which is what the monorepo is for.

## Client

`supportedSchemaVersion` becomes 2.

The provider card gains one line, rendered from `service`, and the line is chosen by the first rule that matches:

| Condition                                  | Line                                                                      |
| ------------------------------------------ | ------------------------------------------------------------------------- |
| `service` is null                          | Nothing                                                                   |
| `service.observedAt` older than 10 minutes | Provider status is stale, with the age                                    |
| `poll.status` is `failed`                  | Provider status could not be read, with the category                      |
| Any component is not `operational`         | The provider reports a problem, naming each such component and its status |
| `capture` is failing                       | The provider reports no problem, so the failure is on this Mac            |
| Otherwise                                  | Nothing                                                                   |

The last rule is the attribution in the other direction: a failing capture against an operational provider points at the Mac, not at the provider.

A `degraded` poll renders the components it found and does not get its own line; the missing component is a connector defect to fix, not a state to show the operator.

The status string is shown as the provider wrote it, with underscores replaced by spaces.
An unlisted value is shown unchanged rather than mapped, for the same reason it is stored unchanged.

## Non-goals

Incident titles and incident feeds, scheduled maintenance, the page-wide indicator, a notification when a provider goes dark, retention of status rows, component groups, and any request beyond the two GETs above.

The gap recorded in `docs/notes/2026-09-04-codex-usage-endpoint-outage.md`, that a provider going dark is silent, stays open.
This spec gives that future notifier something to say; it does not add the notifier.

## Acceptance criteria

1. A test proves a fixture response holding every watched component records a `complete` poll and one row per watched component, and ignores the unwatched ones.
2. A test proves a response missing a watched component records a `degraded` poll under `watched_component_missing` with the components it found.
3. A test proves a connection failure, a non-200 response, and a non-JSON body each record a `failed` poll under their category and no component rows.
4. A test proves a failure on one provider leaves the other provider's poll recorded.
5. A test proves the store rejects a `complete` poll carrying an error category and a `failed` poll without one.
6. A test proves a component status outside the documented set is stored and exported unchanged.
7. A test proves the document carries `service` from the latest poll, carries `service: null` for a database without the status tables, and reports `schemaVersion` 2.
8. A test proves `inspect-latest` runs against a database holding the status tables alone.
9. A client test proves each row of the rendering table above selects its line, including the stale-status rule and the no-problem rule under a failing capture.
10. A client test proves a version-1 document is refused by the version-2 build.
11. `README.md` names both hosts, states what the request carries, and documents the fourth LaunchAgent.
12. A verification note in `docs/notes/` records one real poll against both hosts through the scheduled command, with the rows it wrote.
