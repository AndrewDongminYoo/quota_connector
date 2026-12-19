# Codex Rate-Limit Contract Spike Verification

<!-- cspell:ignore odex pgrep -->

## Scope

This note records privacy-minimal evidence from the one-shot `codex-cli 0.150.0` contract spike.
This file is the durable redacted command receipt for the capture and verification gates.
It intentionally excludes quota percentages, reset timestamps, labels, bucket identifiers, account data, authentication data, standard error, and the raw App Server response.

## Pinned contract

- `codex --version` reported `codex-cli 0.150.0`.
- Stable JSON Schema generation produced 295 files without `--experimental`.
- The reviewed response schema requires top-level `rateLimits` and allows nullable `rateLimitsByLimitId`.
- The reviewed bucket and window types allow nullable `limitId`, `windowDurationMins`, and `resetsAt`.
- The reviewed window schema declares `usedPercent` as an integer without a minimum or maximum.

## Real one-shot capture

The production command ran once against the installed executable after the final contract and lifecycle amendments.
The shell used `set -eu`, so its final zero exit status proves that each command below completed successfully.
The command sequence ran with `apps/connector` as its working directory.
The read-only SQLite inspector was a temporary Dart script using `package:sqlite3` and was removed after it printed the approved aggregate fields.

```bash
set -eu
codex --version
capture_dir=$(mktemp -d /private/tmp/quota-connector-live.XXXXXX)
capture_db="$capture_dir/quota.sqlite"
before_count=$(pgrep -f '[c]odex app-server' | wc -l | tr -d ' ')
dart run bin/quota_connector.dart capture-codex-rate-limits --database "$capture_db"
dart run tool/_inspect_live_capture.dart "$capture_db"
after_count=$(pgrep -f '[c]odex app-server' | wc -l | tr -d ' ')
/bin/unlink "$capture_db"
/bin/rmdir "$capture_dir"
test ! -e "$capture_dir"
```

The redacted shell receipt was:

```plaintext
shellExitCode=0
codexVersion=0.150.0
captureExitCode=0
inspectionExitCode=0
appServerCountBefore=0
appServerCountAfter=0
cleanupExitCode=0
temporaryCaptureRemoved=true
```

The command returned this privacy-minimal acknowledgement:

```json
{
  "accepted": true,
  "provider": "codex",
  "persistedRows": 4,
  "sourceVersion": "0.150.0"
}
```

The normalized SQLite inspection returned these aggregate checks:

```json
{
  "rowCount": 4,
  "providerCount": 1,
  "sourceVersionCount": 1,
  "primaryRows": 3,
  "secondaryRows": 1,
  "nullDurationRows": 0,
  "nullResetRows": 0
}
```

The exact `codex app-server` process count was zero before the command and zero after the command.
The temporary SQLite database and its temporary directory were deleted after inspection.

## Behavioral verification

The final exact-head commands were:

```bash
(cd packages/quota_core && dart format --output=none --set-exit-if-changed lib test && dart analyze && dart test)
(cd apps/connector && dart format --output=none --set-exit-if-changed bin lib test && dart analyze && dart test)
node --check apps/connector/bin/claude_statusline_passthrough.cjs
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
git ls-files -z | xargs -0 cspell --no-gitignore
git diff --check 5d81e1d..HEAD
test -z "$(git status --porcelain)"
test "$(git merge-base main HEAD)" = "$(git rev-parse main)"
```

Every command above returned exit code 0 at implementation head `ee79ee2`.
The subsequent receipt-only documentation change does not modify executable code or test behavior.

- `quota_core` analysis passed and all 15 tests passed.
- `quota_connector` analysis passed and all 34 tests passed.
- Parser tests cover nullable metadata, map precedence, fallback validation, map-key mismatch, integral finite percentages without an invented range, and UTC reset conversion.
- Process tests cover strict UTF-8 and JSONL parsing, version mismatch, both response timeouts, standard error drainage, graceful shutdown, terminate-grace exit, force-kill escalation, shutdown-failure precedence, and owned-child cleanup.
- Process-level CLI tests cover normalized SQLite persistence and prove that version mismatch starts no App Server and creates no database.
