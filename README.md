# Agent Connector UI

Agent Connector UI is a privacy-minimal personal usage connector for Claude and Codex.
The first implementation milestone ingests Claude Code status-line quota snapshots into local SQLite storage.

## Current scope

The connector accepts fixture-compatible Claude status-line JSON, normalizes 5-hour and 7-day quota fields, replaces the raw session identifier with an installation-keyed HMAC, and stores the result locally.
A quota window carries `resets_at` as epoch seconds or as an ISO-8601 string.

The status line renders far more often than quota state changes, so the connector keeps one Claude observation per five minutes and answers `"skipped": true` for the rest.
That interval matches the Codex capture cadence, which gives both providers the same row density.

The Claude status-line passthrough sends only the normalized quota input to the connector and forwards the original JSON to the existing renderer byte-for-byte.
Connector failures and a 250ms connector timeout do not change the renderer input or the passthrough exit code.

The repository does not install the adapter, the notifier schedule, or edit Claude settings automatically.
The milestone does not start a background daemon, call provider or relay APIs, deliver anything off this machine, or include mobile UI.

## Verify locally

```sh
cd packages/quota_core && dart analyze && dart test
cd apps/connector && dart analyze && dart test
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
dart build cli --target apps/connector/bin/quota_connector.dart --output <temporary directory>
```

`sqlite3 3.5.2` uses a native code asset, so the deployable command is a CLI bundle containing `bundle/bin/quota_connector` and `bundle/lib/libsqlite3.dylib`.
Do not deploy only the executable or replace this command with `dart compile exe`.

The tested pipeline shape is:

```sh
node <absolute adapter path> --connector <bundle executable path> --database <absolute database path> | node "$HOME/.claude/hooks/statusline.cjs"
```

## User-local installation

The verified user-local installation keeps the complete CLI bundle together and separates executable files from local state:

- CLI bundle: `$HOME/.local/share/quota_connector/cli/`
- Passthrough adapter: `$HOME/.local/share/quota_connector/claude_statusline_passthrough.cjs`
- SQLite state: `$HOME/.local/state/quota_connector/quota.sqlite3`
- Existing renderer: `$HOME/.claude/hooks/statusline.cjs`

Activation changes only `statusLine.command` in `$HOME/.claude/settings.json`:

```json
{
  "statusLine": {
    "command": "node \"$HOME/.local/share/quota_connector/claude_statusline_passthrough.cjs\" --connector \"$HOME/.local/share/quota_connector/cli/bundle/bin/quota_connector\" --database \"$HOME/.local/state/quota_connector/quota.sqlite3\" | node \"$HOME/.claude/hooks/statusline.cjs\"",
    "type": "command"
  }
}
```

## Inspect the latest observations

The user-local PATH entry reads the latest stored Claude row and the complete latest Codex observation without modifying the SQLite database:

```sh
quota_connector inspect-latest --json
```

Use an explicit absolute database path when inspecting another connector database:

```sh
quota_connector inspect-latest --json --database /absolute/path/to/quota.sqlite3
```

A provider value is `null` when that provider has no stored rows.
When a Claude row exists without quota windows, the command preserves its observation time and returns `fiveHour: null` and `sevenDay: null` instead of falling back to an older row.
The JSON does not expose the Claude session HMAC or the selected database path.

## Inspect quota re-issues

The same read-only PATH entry reports every point where a provider replaced a quota window, which is the signal a future notifier would act on:

```sh
quota_connector inspect-resets --json
```

It accepts the same `--database` override as `inspect-latest`, and a provider value is `null` when that provider has no stored table.

A re-issue requires two things at once: the used percentage fell, **and** the window boundary moved further ahead than the elapsed time explains.
`resetShiftMinutes` reports that unexplained part, and `windowMinutes` gives the declared window length to compare it against.

Both halves are necessary because each one alone reports events that did not happen.
Claude's windows trail the recent past, so the percentage falls on its own as old usage ages out while `resets_at` stays put.
The Codex `codex` bucket does the opposite and advances `resets_at` on every capture while nothing resets.

Each re-issue is then measured against the boundary the previous observation had advertised, which `predictedResetAt` repeats.
`early` is true when the quota came back **before** that boundary, meaning the provider diverged from what it had predicted; that is the subset a notifier should act on.
A re-issue at or after the advertised boundary is the window rolling over on schedule, and so is one seen after a capture gap long enough that the boundary had already passed.

Rollback restores the original renderer command without deleting the installed bundle, adapter, or SQLite state:

```json
{
  "statusLine": {
    "command": "node \"$HOME/.claude/hooks/statusline.cjs\"",
    "type": "command"
  }
}
```

## Notify on a quota re-issue

The notifier turns the re-issues above into desktop notifications, announcing each one once rather than on every tick of a schedule:

```sh
quota_connector notify-quota-reissues --json --database /absolute/path/to/quota.sqlite3
```

It answers with what it did, for example `{"accepted":true,"backfilled":false,"recorded":1,"delivered":1,"failed":0}`.

The first run against a database that already holds history records every existing re-issue and delivers nothing, because otherwise it would put one banner on screen per historical event.
`backfilled` is true for exactly that run.

A re-issue is announced at most once.
The row is written before delivery is attempted and stays there when delivery fails, because a notifier that retries a failed delivery every five minutes is worse than one that misses an event.
`delivered` in `quota_reissue_notifications` records which of the two happened.

Scheduling is a manual step, like the status-line activation above.
A LaunchAgent under `$HOME/Library/LaunchAgents/`, matching the Codex capture cadence:

```xml
<key>ProgramArguments</key>
<array>
  <string>/absolute/path/to/bundle/bin/quota_connector</string>
  <string>notify-quota-reissues</string>
  <string>--json</string>
  <string>--database</string>
  <string>/absolute/path/to/quota.sqlite3</string>
</array>
<key>StartInterval</key>
<integer>300</integer>
```

Three limits of the delivery path are worth knowing before relying on it:

- The notification is attributed to Script Editor, because `osascript` carries no bundle identifier of its own. Turning off Script Editor notifications silences this connector along with every other script on the machine.
- An active Focus mode suppresses the banner, and the notifier cannot detect that.
- The `presented` column of the macOS notification database does not report whether a banner appeared, so nothing here proves a notification reached your eyes.


## Measured behavior

Measured on 2026-08-27 with Node.js 24.19.0 and Dart 3.13.1.
These observations are local measurements rather than latency targets.

The connector transport used one cold call, five warm-up calls, 100 sequential samples, 80 samples in ten batches at concurrency 8, and 100 connector-unavailable samples.
The cold call took 83.3ms.

| Transport path | p50 | p95 | Worst |
| --- | ---: | ---: | ---: |
| Sequential adapter | 40.4ms | 66.8ms | 127.2ms |
| Overlapping adapter | 78.6ms | 100.2ms | 105.5ms |
| Connector unavailable | 25.5ms | 28.6ms | 80.1ms |

A 100ms SQLite busy timeout persisted all 236 expected snapshots in the repeated and overlapping run.

The renderer comparison used 50 samples per path and kept the rendered output byte-identical.

| Renderer path | p50 | p95 | Worst |
| --- | ---: | ---: | ---: |
| Existing renderer | 42.9ms | 47.3ms | 48.8ms |
| Adapter and renderer | 78.2ms | 83.4ms | 140.5ms |
| Unavailable connector and renderer | 67.3ms | 72.5ms | 79.2ms |

The installed smoke check on 2026-08-27 used 10 adapter-and-renderer samples with the installed bundle and a temporary SQLite database.
It measured p50 at 63.1ms and p95 and worst at 81.9ms.

## Ingestion spike verification

Verified on 2026-08-27 with Dart 3.13.1:

- `packages/quota_core`: 3 tests passed and `dart analyze` found no issues.
- `apps/connector`: 6 tests passed and `dart analyze` found no issues.
- The Node.js passthrough suite passed 4 tests.
- The CLI fixture returned `accepted: true`, persisted the expected quota values, and the database byte scan found no raw test session ID.

## License boundary

This repository is an independent implementation.
It does not copy Agent Cat Connectors source code, schemas, fixtures, scripts, or product-specific APIs.
