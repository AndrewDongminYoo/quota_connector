# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Read `AGENTS.md` first

`AGENTS.md` owns the binding constraints of this repository and is not restated here: the scope boundary, the privacy contract for persisted data, the test-first requirement for production Dart code, and the Trunk configuration rule.
`README.md` owns the user-facing installation paths, the `statusLine.command` wiring, and the measured latency tables.

## Commands

Dart commands run per workspace package, not from the workspace root, which is how CI invokes them.

```sh
cd packages/quota_core && dart analyze && dart test
cd apps/connector && dart analyze && dart test
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
```

A single Dart test file:

```sh
cd apps/connector && dart test test/inspect_latest_cli_test.dart
```

CI additionally runs `dart format --output=none --set-exit-if-changed` over `packages/quota_core/{lib,test}` and `apps/connector/{bin,lib,test}`, `node --check` on the passthrough adapter, and cspell over every tracked file.

## The deployable is a CLI bundle, never a compiled executable

`sqlite3` 3.5.2 loads through a native code asset, so the deployable is a bundle rather than a single binary.
Build it with `dart build cli` and keep `bundle/bin/quota_connector` together with `bundle/lib/libsqlite3.dylib`; `README.md` records the exact invocation and forbids both `dart compile exe` and shipping the executable alone.

## Architecture

`packages/quota_core` owns provider-neutral parsing and has no I/O dependency: `ClaudeStatuslineSnapshot.parse` normalizes the status-line event and derives the session HMAC, `CodexRateLimitsSnapshot.parse` normalizes an App Server response into `AccountQuotaWindowSnapshot` values, and both throw `FormatException` on any contract violation.

`apps/connector` owns every side effect.
`bin/cli_usage.dart` defines command names, help, examples and flag validation.
`bin/quota_connector.dart` handles help and argument errors before reading stdin.
Keep the command parsers and the shared flag definitions in sync.
Only help uses plain text on stdout.
Errors retain the JSON response and put corrective guidance on stderr.

`bin/claude_statusline_passthrough.cjs` is the Claude status-line adapter.
It must stay fail-open: it writes the original stdin back to standard output in a `finally` block, and a connector failure or the 250ms `spawnSync` timeout must never change the renderer input or the exit code.

### One SQLite file, independent stores

`SqliteQuotaSnapshotStore` (Claude) and `SqliteAccountQuotaWindowStore` (Codex) each run their own `CREATE TABLE IF NOT EXISTS` statements against the same database path on `open()`.
Antigravity writes only normalized Gemini windows or failure categories to `antigravity_snapshots`.
`capture-claude-usage` writes Claude windows through `SqliteQuotaSnapshotStore` and records each run in `claude_usage_capture_attempts`, which no reader queries.
A database may contain only one provider, so readers use `tableExists` before accessing provider tables.
Adding a table means adding its guard to the reader as well.

The Claude installation secret is a 32-byte blob in `connector_metadata` and is created on first open; it is the HMAC key for `session_key` and must never leave the database.

### The Codex capture-status invariant

`complete` holds exactly when `errorCategory` is null, and this is enforced in three separate places: the `ArgumentError` in `SqliteAccountQuotaWindowStore._save`, the SQL `CHECK` constraint on `account_quota_capture_attempts`, and the `FormatException` in `SqliteLatestQuotaReader`.
A change to the status set has to move all three together.

A `degraded` capture stores the single-bucket fallback windows from `rateLimits` after `rateLimitsByLimitId` fails to parse, while a `failed` capture stores an attempt row with no windows.
`_MapContractMismatch` deliberately escapes the fallback path so that a bucket whose `limitId` disagrees with its map key is a hard failure rather than a silent downgrade.

## Codex contract authority

`tool/fixtures/codex_app_server/version.txt` pins the Codex CLI release used to generate both stable and experimental schemas for the two account responses the connector reads.
When it conflicts with the online Codex documentation, the generated schema controls and the conflict is recorded in `docs/notes/`.
The original 0.150.0 fixtures remain available for the historical spike.

Run these commands from the repository root with the pinned Codex CLI installed.

```plaintext
bash tool/generate_codex_schemas.sh "$(cat tool/fixtures/codex_app_server/version.txt)" tool/fixtures/codex_app_server
node --test tool/codex_schema_contract_test.cjs
```

The daily schema workflow opens or updates a review pull request only when the generated account schemas change.
Allow GitHub Actions to create pull requests in the repository settings to enable this workflow.
Approve the pull request's workflow runs on GitHub when prompted and merge manually after resolving any incompatibilities.

## Documentation and spelling

Approved work is specified in `docs/specs/`, planned in `docs/plans/`, and its verification evidence recorded in `docs/notes/`.
CI runs cspell over every tracked file, so a new proper noun or identifier appearing in prose belongs in `.cspell/custom-dictionary.txt`; `tool/fixtures/**` is already excluded from the scan.
