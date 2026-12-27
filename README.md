# Agent Connector UI

Agent Connector UI tracks Claude, Codex and Antigravity Gemini quotas locally.

## Quick start

Use Dart 3.13.7 or a compatible newer 3.x SDK on Linux or macOS.
Node.js 24 runs the optional Claude adapter.
Live collection requires the corresponding signed-in provider CLI.
QuotaBar requires macOS 14 and Swift 6, and the optional iOS client requires Flutter and Xcode on macOS.

Run this offline smoke test from the repository root after dependency resolution.
The temporary database uses synthetic input and never needs a provider login.

```sh
dart pub get
sample_dir="$(mktemp -d)"
dart run apps/connector/bin/quota_connector.dart ingest-claude-statusline --database "$sample_dir/quota.sqlite3" < apps/connector/test/fixtures/claude_statusline_quota.json
dart run apps/connector/bin/quota_connector.dart inspect-latest --json --database "$sample_dir/quota.sqlite3"
```

Expect an accepted Claude observation with 72.5% used over five hours and 43% used over seven days.
Weekly balance means 100 minus the weekly percentage used, so this example has 57% remaining.
A missing reading is unknown, even if a shorter window has data.

For a fresh local install, keep the entire generated bundle and put its bin directory on your PATH.

```sh
install_dir="$HOME/.local/share/quota_connector"
mkdir -p "$install_dir" "$HOME/.local/state/quota_connector"
dart build cli --target apps/connector/bin/quota_connector.dart --output "$install_dir/cli"
cp apps/connector/bin/claude_statusline_passthrough.cjs "$install_dir/"
export PATH="$install_dir/cli/bundle/bin:$PATH"
```

Back up your current renderer configuration before [activating Claude](#user-local-installation).
After switching logins, start a new Claude session.
For Codex, run `quota_connector capture-codex-rate-limits --database "$HOME/.local/state/quota_connector/quota.sqlite3"` after signing in.
Inspect the result with `quota_connector inspect-latest --json`.
Use `quota_connector --help` to list commands and `quota_connector <command> --help` for options and examples.
A synced export can leave the machine through the chosen file service and contains pseudonymous account keys, quota readings and timestamps.
Keep the database private because it contains the installation secret as well as observations.

To uninstall, restore the previous renderer, unload only the jobs you installed, quit QuotaBar and remove the PATH entry and installed bundle.
Keep the state directory for continuity or explicitly delete it along with any synced copies and registrations when retiring the installation.
Removing the database loses account correlation and alert history.

## Current scope

The connector accepts fixture-compatible Claude status-line JSON, normalizes 5-hour and 7-day quota fields, replaces the raw session identifier with an installation-keyed HMAC, and stores the result locally.
A quota window carries `resets_at` as epoch seconds or as an ISO-8601 string.

The status line renders far more often than quota state changes, so the connector keeps one Claude observation per account per five minutes and answers `"skipped": true` for the rest.
That interval matches the Codex capture cadence, which gives both providers the same row density.
An event without a 5-hour or 7-day window, such as one from an API key session, is also skipped and does not consume the interval.

The Claude status-line passthrough reads the current account and organization UUIDs from the local Claude configuration and forwards them with the normalized quota input over the local pipe.
It forwards the original JSON to the existing renderer byte-for-byte.
The connector skips observations when an existing session conflicts with the current login.
It also skips an observation whose 7-day reset time belongs to another known account, because the login metadata and the quota can disagree while logins are switched.
This check cannot separate accounts that share the same 7-day reset time.
Codex pairs the user ID (or email if unavailable) with the account ID from the quota snapshot or the workspace routing ID from `account/read`.
The collector requests experimental workspace routing metadata and leaves the observation unassigned if the IDs disagree or the identity is incomplete.
Only the installation-keyed HMAC of the provider and identity is stored as `account_key`.
Existing observations and captures without identity metadata remain unassigned.
Connector failures and a 250ms connector timeout do not change the renderer input or the passthrough exit code.

The repository does not install the adapter, the notifier schedule, the export schedule, or edit Claude settings automatically.
The milestone does not start a background daemon or call provider or relay APIs for quota.
The mobile client includes the state screen and an outage-alert setup action.

`export-state` writes the interpreted quota summary to a path that the operator chooses for a client on another device.
After the monitor claims a provider transition, it sends one grouped APNs alert that contains provider transition text.
The installation secret and every session key stay in the database.
The monitor does not put a device token, signing material, APNs response body, or local path in SQLite or JSON output.

The connector makes two kinds of network request of its own.
`capture-provider-status` fetches `https://status.openai.com/api/v2/components.json` and `https://status.claude.com/api/v2/components.json`, anonymously, every five minutes when scheduled.
These status-feed requests carry no credential, cookie, identifier, or header beyond what `dart:io` sends on every request.
Nothing about this installation reaches either status host.
`monitor-provider-status` sends one APNs request only after it claims one or more provider transitions.

## Verify locally

```sh
(cd packages/quota_core && dart analyze && dart test)
(cd apps/connector && dart analyze && dart test -j 1)
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
dart build cli --target apps/connector/bin/quota_connector.dart --output "$(mktemp -d)/cli"
```

The iOS client is verified on its own, because it is not a member of the root pub workspace:

```sh
cd apps/mobile && flutter pub get && flutter analyze && flutter test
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

## Capture Gemini usage

Use an authenticated [Antigravity CLI](https://antigravity.google/docs/cli/commands/usage/) with JSON usage support (tested against 1.5.30).

```sh
quota_connector capture-antigravity --database "$HOME/.local/state/quota_connector/quota.sqlite3"
```

This runs `agy usage --json` with closed input and a 20-second timeout.
The CLI may contact Google using its own authentication.
The connector stores observation time, source, normalized Gemini usage and reset times or a failure category.
It discards conversation IDs, raw output and all other model groups.
Each reading is unassigned because the response supplies no reliable account identity.
Export state after capture to refresh the clients.
Use a separate database per login to avoid mixing unassigned histories.

## Capture Claude usage without a session

The status line reports quota only while an interactive session renders it.
This command is a low-frequency backup for the current login:

```sh
quota_connector capture-claude-usage --database "$HOME/.local/state/quota_connector/quota.sqlite3"
```

It answers `"skipped": true` and starts nothing when the latest observation of the current account is less than 30 minutes old.
Otherwise it runs `claude -p '/usage'` once with JSON output, closed input, no tools, no saved session and a 60-second timeout.
Claude Code contacts Anthropic using its own authentication, and the run makes no model request.
The connector reads the account and organization UUIDs from the local Claude configuration and never reads the OAuth credentials.
It passes only the variables that find the login and configure a proxy or certificates, so an API key or token in the environment cannot select another account.

Only the current login is covered.
Other accounts keep their last observation, and a login change during the run stores nothing.
The connector stores the 5-hour and 7-day windows as a normal Claude observation, and it records the time, status and failure category of each run.
A run that the session, account or interval check rejects is also reported as skipped.

The usage report format is [documented as experimental](https://code.claude.com/docs/en/agent-sdk/typescript#sdkusagereport) and was tested against Claude Code 2.1.358.
A setup without a claude.ai login, such as one that uses only an API key, fails with `claude_login_missing` before Claude Code starts.
A run whose output has no report, as in older versions, fails with `claude_usage_report_missing`.
The [capture specification](docs/specs/2026-12-26-claude-usage-backup-capture.md) lists every failure category.

Scheduling is a manual step, and 30 minutes is the intended cadence.
A run that finds a fresh observation leaves the capture to the next run, so a reading can become about one hour old.
A LaunchAgent does not inherit the shell `PATH`, so include the directory that contains `claude`:

```xml
<key>EnvironmentVariables</key>
<dict>
  <key>PATH</key>
  <string>/absolute/path/to/claude/directory:/usr/bin:/bin</string>
</dict>
<key>ProgramArguments</key>
<array>
  <string>/absolute/path/to/bundle/bin/quota_connector</string>
  <string>capture-claude-usage</string>
  <string>--database</string>
  <string>/absolute/path/to/quota.sqlite3</string>
</array>
<key>StartInterval</key>
<integer>1800</integer>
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

## Preview notifications

Add `--dry-run` to `notify-quota-reissues --json` or `monitor-provider-status --json --database <absolute-path>` to preview pending and suppressed transitions without claiming them or loading credentials.
`notify-capture-failures --json --dry-run` reports whether an alert is pending without claiming it.
Antigravity tracks Gemini exhaustion and recovery separately for each window.
A missing bucket or reset timestamp change alone never triggers an alert.

## Notify on a quota re-issue

The notifier turns the re-issues above into native macOS notifications from QuotaBar.
Open the built QuotaBar app, select **리셋 알림 테스트** in its panel, and allow notifications when macOS asks.
Manage the permission in System Settings under Notifications → QuotaBar.

The notifier uses `/Applications/QuotaBar.app` by default.
Set `QUOTA_BAR_APP` to the absolute path of the built app bundle for any other location:

```sh
QUOTA_BAR_APP=/absolute/path/to/QuotaBar.app quota_connector notify-quota-reissues \
  --json --database /absolute/path/to/quota.sqlite3
```

It answers with what it did, for example `{"accepted":true,"backfilled":false,"recorded":1,"delivered":1,"failed":0}`.

The first run against a database that already holds history records every existing re-issue and delivers nothing, because otherwise it would put one banner on screen per historical event.
`backfilled` is true for exactly that run.

A re-issue is announced at most once.
If a new re-issue is pending and the app or permission is unavailable, the command reports `notification_unavailable` and leaves the event pending.
The row is written before delivery is attempted and stays there when delivery fails, because a notifier that retries a failed delivery every five minutes is worse than one that misses an event.
`delivered` in `quota_reissue_notifications` records whether macOS accepted the notification request.
Focus and notification settings control how macOS presents an accepted request.

Scheduling is a manual step, like the status-line activation above.
A LaunchAgent under `$HOME/Library/LaunchAgents/` can match the Codex capture cadence.
Set `QUOTA_BAR_APP` in its `EnvironmentVariables` dictionary if you use a custom app location.
The LaunchAgent runs the app bundle's notification command, so the menu bar can be closed:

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

## Notify when Codex capture keeps failing

`notify-capture-failures` sends one native macOS notification when Codex capture has failed 6 times in a row, which is about 30 minutes at a five-minute cadence.
It uses the same QuotaBar app, notification permission and `QUOTA_BAR_APP` setting as the re-issue notifier:

```sh
QUOTA_BAR_APP=/absolute/path/to/QuotaBar.app quota_connector notify-capture-failures \
  --json --database /absolute/path/to/quota.sqlite3
```

It answers with what it did, for example `{"accepted":true,"failedAttempts":6,"recorded":1,"delivered":1,"failed":0}`.
`failedAttempts` is the length of the current run of failures.
A `complete` or `degraded` capture of any account ends the run, and a later run can alert again.

The Korean text gives the number of failed attempts and the latest cause.
Each run is announced at most once, and there is no recovery alert.
Runs that ended before the command looks are never announced, but a run that is still current on the first use is.
If the app or permission is unavailable, the command reports `notification_unavailable` and the next run can still alert.
A failed delivery is reported in `failed` and is not retried.
`codex_capture_failure_notifications` in the database records each announced run.

The command cannot detect a capture job that no longer runs, because such a job stores no failed attempt.

Scheduling is a manual step.
Use a separate LaunchAgent that matches the Codex capture cadence, and omit `EnvironmentVariables` if the app is `/Applications/QuotaBar.app`:

```xml
<key>EnvironmentVariables</key>
<dict>
  <key>QUOTA_BAR_APP</key>
  <string>/absolute/path/to/QuotaBar.app</string>
</dict>
<key>ProgramArguments</key>
<array>
  <string>/absolute/path/to/bundle/bin/quota_connector</string>
  <string>notify-capture-failures</string>
  <string>--json</string>
  <string>--database</string>
  <string>/absolute/path/to/quota.sqlite3</string>
</array>
<key>StartInterval</key>
<integer>300</integer>
```

## Export state for a client

A client on another device reads one interpreted document rather than the database:

```sh
quota_connector export-state --json --database /absolute/path/to/quota.sqlite3 --output /absolute/path/to/quota-state.json
```

Both paths are required and absolute, so no iCloud container or state location is baked into the binary.
The file is replaced whole through a temporary file in the same directory, so a reader sees the previous document or the new one and never a partial one, and a failure before the rename leaves the previous document untouched.

The interpretation is the point of the command. The stored numbers mislead when read raw, so the document settles two things the client must not re-derive:

- `boundary` says whether a window's reset time is a real deadline. It is `fixed` when the boundary held across observations, `sliding` when it advanced with the clock instead, and `unknown` when there is too little history. One Codex bucket slides on every capture, so a countdown drawn from it would never reach zero.
- `projection` says whether the current pace runs out before the window turns over, giving `usedPercentAtReset` and an `exhaustedAt` when it does. It is withheld for a sliding boundary and for fewer than three observations, and `sampleCount` always reports how many observations backed it.

`generatedAt` is how a client detects a Mac that stopped reporting. That failure is silent: when the capture job dies nothing is written and the last document simply stays.
For Codex, `capture` repeats the last capture status, which separates a sleeping Mac from a failing capture. The document does not include Claude usage runs, so its `capture` is null and its observation age is the only signal.

`service` carries the latest provider status poll for each provider, with its own `observedAt`, the poll's own `status` and `error` in the shape of `capture`, and the watched components with the status value that the provider published.
It is null for a provider whose database has never recorded a poll.
The document uses `schemaVersion` 2 from this release, and the app refuses version 1.

`schemaVersion` is the compatibility gate.
A client that does not recognize the version should say so rather than render a guess.

Scheduling the export is a manual step, the same as the notifier's, and `docs/specs/2026-09-03-client-state-export.md` holds the full contract.

### Run the macOS menu bar client

On macOS 14 or later with Swift 6, run these commands from the repository root.

```sh
swift test --package-path apps/macos
apps/macos/build-app.sh
open apps/macos/.build/QuotaBar.app
```

Click Quota in the menu bar and choose the exported JSON file.
To open a specific file at launch, append `--args /absolute/path/to/quota-state.json` to the open command.
QuotaBar keeps the selection in memory and rereads the file every 30 seconds.
It does not schedule exports or collect usage.

The latest observation for each service stays in `providers` for existing readers.
QuotaBar also reads `otherAccounts` and distinguishes entries by their optional `accountKey` HMAC.
Use the four-character account menu to assign a local personal or work label.
The menu bar and details panel hide unassigned history while the export includes an identified account for the same provider.
Gemini appears under its own icon and name using data from Antigravity.
The panel retains the last observation time for each account in the 24-hour export window.
The menu percentage and panel bar show the remaining percentage for the Claude seven-day window, the main Codex 10080-minute window or the Antigravity Gemini weekly window.
A missing weekly window or a legacy Codex export without durations displays a dash.
The panel highlights a weekly balance of 10% or less and flags exports older than ten minutes.
The panel shows reset times only for fixed boundaries.

## Capture provider status

When a capture fails, the failure category alone does not identify the cause.
This command records what the provider's status page says about the components that the captures use:

```sh
quota_connector capture-provider-status --json --database /absolute/path/to/quota.sqlite3
```

The command polls both providers in one run and stores each poll as an attempt row.
It stores one component row for each watched component that a complete or degraded poll returns.
The command exits 0 only when both polls complete.
A failure on one provider does not stop the other provider from being recorded.
The command does not retry inside a run because the next scheduled run is the retry.

The watched components are `Codex API` and `CLI` on OpenAI's page and `Claude Code` and `Claude API (api.anthropic.com)` on Claude's page.
A missing watched name produces a `degraded` poll with `watched_component_missing`, so a rename is visible instead of silent.

`export-state` attaches the latest poll to each provider as `service`.
The app renders one line from this value: the non-operational components by name, or, when the capture fails and the provider reports no problem, a statement that the failure is on this Mac.

Scheduling is a manual step, like the other three jobs.
Use a fourth LaunchAgent with the same cadence:

```xml
<key>ProgramArguments</key>
<array>
  <string>/absolute/path/to/bundle/bin/quota_connector</string>
  <string>capture-provider-status</string>
  <string>--json</string>
  <string>--database</string>
  <string>/absolute/path/to/quota.sqlite3</string>
</array>
<key>StartInterval</key>
<integer>300</integer>
```

## Optional Apple configuration

The [iOS setup](apps/mobile/README.md#apple-configuration) describes local signing and iCloud overrides.
Set `QUOTA_ICLOUD_CONTAINER` in the connector process to the same container and `QUOTA_APNS_SERVICE` to the name of the existing Keychain service.
Defaults are `iCloud.com.example.quotaconnector` and `com.example.quotaconnector.apns`.
Existing installations must set both values in the scheduler before upgrading to continue using their current registrations and credentials.
The Keychain accounts are `team-id`, `key-id`, `signing-key` and `topic`.
Set `topic` to the resolved app bundle identifier.
Keep credentials out of the checkout and never include the signing key in command arguments.

## Monitor provider status alerts

Schedule provider-status capture every five minutes.
Run `monitor-provider-status` after each capture.
The repository documents this order but does not install or replace a LaunchAgent.

Use this command:

```sh
quota_connector monitor-provider-status --json --database <absolute path> [--registration-file <absolute path>]
```

The production monitor follows this sequence:

```plaintext
capture provider status every five minutes
preview fresh transitions and apply silent baselines
stop without reading registration or Keychain when no transition is pending
read push-registration.json and APNs credentials only when a transition is pending
re-read current provider status and claim all current provider transitions in one grouped attempt
send one grouped APNs alert
```

The production monitor finds `push-registration.json` in the operator's iCloud Drive container.
The `Quota Mobile` folder and registration document are visible in Files and Finder.
This setting does not create a public sharing link.
Local development and tests can use `--registration-file` with an explicit registration document.
Production scheduling does not use the override.
The command does not print the resolved registration path.

The monitor claims all current provider transitions in one grouped attempt before it starts an APNs request.
The grouped attempt has at most one send attempt.
The monitor does not retry a failed attempt.
At-most-once attempts do not guarantee that APNs accepts, delivers, displays, or preserves an alert.

Status-feed failures and local capture failures never trigger an outage alert.
Only a fresh provider-status snapshot with incident evidence can open an incident transition.
Failed, stale, and missing-only polls cannot create an outage alert.
A degraded poll can create an outage alert only when it includes an actual non-operational watched component.

Apple capability activation, APNs key creation, Keychain import, LaunchAgent replacement, and physical-device installation are separate manually approved operations.
The repository does not perform these operations automatically.

## Measured behavior

Measured on 2026-08-27 with Node.js 24.19.0 and Dart 3.13.1.
These observations are local measurements rather than latency targets.

The connector transport used one cold call, five warm-up calls, 100 sequential samples, 80 samples in ten batches at concurrency 8, and 100 connector-unavailable samples.
The cold call took 83.3ms.

| Transport path        |    p50 |     p95 |   Worst |
| --------------------- | -----: | ------: | ------: |
| Sequential adapter    | 40.4ms |  66.8ms | 127.2ms |
| Overlapping adapter   | 78.6ms | 100.2ms | 105.5ms |
| Connector unavailable | 25.5ms |  28.6ms |  80.1ms |

A 100ms SQLite busy timeout persisted all 236 expected snapshots in the repeated and overlapping run.

The renderer comparison used 50 samples per path and kept the rendered output byte-identical.

| Renderer path                      |    p50 |    p95 |   Worst |
| ---------------------------------- | -----: | -----: | ------: |
| Existing renderer                  | 42.9ms | 47.3ms |  48.8ms |
| Adapter and renderer               | 78.2ms | 83.4ms | 140.5ms |
| Unavailable connector and renderer | 67.3ms | 72.5ms |  79.2ms |

The installed smoke check on 2026-08-27 used 10 adapter-and-renderer samples with the installed bundle and a temporary SQLite database.
It measured p50 at 63.1ms and p95 and worst at 81.9ms.

## Ingestion spike verification

Verified on 2026-08-27 with Dart 3.13.1:

- `packages/quota_core`: 3 tests passed and `dart analyze` found no issues.
- `apps/connector`: 6 tests passed and `dart analyze` found no issues.
- The Node.js passthrough suite passed 4 tests.
- The CLI fixture returned `accepted: true`, persisted the expected quota values, and the database byte scan found no raw test session ID.

## License boundary

Original code is available under the [MIT License](LICENSE).
See [third-party notices](THIRD_PARTY_NOTICES.md) for bundled assets and generated schemas.

This repository is an independent implementation.
It does not copy Agent Cat Connectors source code, schemas, fixtures, scripts, or product-specific APIs.
