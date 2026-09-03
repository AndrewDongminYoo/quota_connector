# Codex Rate-Limit Contract Spike Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task.
> Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Query the installed `codex-cli 0.150.0` App Server once and atomically persist every account quota window without losing nullable contract fields.

**Architecture:** `quota_core` owns the provider-neutral account quota model and the Codex response parser.
`quota_connector` owns a separate account quota SQLite store, a bounded stdio App Server client, and the one-shot CLI command.
The client keeps the raw response in memory only until the parser projects approved fields.

**Tech Stack:** Dart 3.13.1, `dart:async`, `dart:convert`, `dart:io`, `sqlite3` 3.5.2, and `package:test`.

**Spec:** `docs/specs/2026-08-27-codex-rate-limit-contract-spike.md`

## Global Constraints

- Use the generated stable schema under `tool/fixtures/codex_app_server_0_150_0_schema` as the `0.150.0` contract authority.
- Do not pass `--experimental` to the schema generator or App Server.
- Do not add a dependency.
- Do not read or modify `~/.codex` directly.
- Do not persist or print a raw App Server response, standard error payload, account detail, credential, prompt, source path, repository name, or session identifier.
- Preserve nullable `limitId`, `windowDurationMins`, and `resetsAt` values.
- Enforce the pinned schema's integral `usedPercent` type without adding a percentage range bound.
- Persist all rows from one response with one `observedAt` value in one SQLite transaction.
- Run the affected package test after each behavior change.
- Do not add polling, notification handling, retries, daemon support, launchd support, usage aggregation, or Claude table migration.

---

### Task 1: Pin and verify the `0.150.0` contract evidence

**Files:**

- Create: `tool/fixtures/codex_app_server_0_150_0_schema/**`
- Modify: `docs/specs/2026-08-27-codex-rate-limit-contract-spike.md`
- Create: `docs/plans/2026-08-27-codex-rate-limit-contract-spike.md`

**Interfaces:**

- Consumes: The installed executable resolved by `command -v codex`, reporting `codex-cli 0.150.0`.
- Produces: Version-pinned schema evidence and the approved implementation contract.

- [x] **Step 1: Verify the installed version and generate the stable schema**

```bash
codex --version
codex app-server generate-json-schema \
  --out tool/fixtures/codex_app_server_0_150_0_schema
```

Expected: The first command prints `codex-cli 0.150.0` and the generator exits with code 0.

- [x] **Step 2: Verify the reviewed nullability and required fields**

```bash
jq '{required, properties: {rateLimits: .properties.rateLimits, rateLimitsByLimitId: .properties.rateLimitsByLimitId}, snapshot: .definitions.RateLimitSnapshot.properties, window: .definitions.RateLimitWindow}' \
  tool/fixtures/codex_app_server_0_150_0_schema/v2/GetAccountRateLimitsResponse.json
```

Expected: `rateLimits` is required, `rateLimitsByLimitId` is nullable, and the three reviewed fields allow `null`.

- [x] **Step 3: Verify that generated evidence contains no local private paths**

```bash
if rg -n '/Users/|/Volumes/' tool/fixtures/codex_app_server_0_150_0_schema; then
  exit 1
fi
```

Expected: The scan returns no matches.

- [x] **Step 4: Verify the amended documents**

```bash
cspell --no-gitignore docs/specs/2026-08-27-codex-rate-limit-contract-spike.md docs/plans/2026-08-27-codex-rate-limit-contract-spike.md
git diff --check
```

Expected: CSpell reports zero issues and `git diff --check` exits with code 0.

- [x] **Step 5: Commit the contract evidence and documents by concern**

```bash
git add tool/fixtures/codex_app_server_0_150_0_schema
git commit -m "chore(codex): pin App Server 0.150.0 schema"
git add docs/specs/2026-08-27-codex-rate-limit-contract-spike.md docs/plans/2026-08-27-codex-rate-limit-contract-spike.md
git commit -m "docs: amend Codex rate-limit contract spike"
```

### Task 2: Parse Codex account quota buckets without semantic loss

**Files:**

- Create: `packages/quota_core/lib/src/account_quota_window_snapshot.dart`
- Create: `packages/quota_core/lib/src/codex_rate_limits_snapshot.dart`
- Modify: `packages/quota_core/lib/quota_core.dart`
- Create: `packages/quota_core/test/codex_rate_limits_snapshot_test.dart`
- Create: `packages/quota_core/test/fixtures/codex_rate_limits_read_sanitized.json`

**Interfaces:**

- Consumes: A decoded `account/rateLimits/read` result, one UTC observation time, and the observed source version.
- Produces: `CodexRateLimitsSnapshot.parse(Map<String, Object?> result, {required DateTime observedAt, required String sourceVersion})` with `List<AccountQuotaWindowSnapshot> windows`.

- [x] **Step 1: Add a sanitized response-shape fixture**

Use deterministic identifiers, percentages, and timestamps.
Keep only `rateLimits`, `rateLimitsByLimitId`, approved bucket fields, approved window fields, and deliberate unknown test fields.

```json
{
  "rateLimits": {
    "limitId": "codex",
    "limitName": "Codex",
    "primary": {
      "usedPercent": 12,
      "windowDurationMins": 15,
      "resetsAt": 1787792400
    },
    "secondary": null
  },
  "rateLimitsByLimitId": {
    "codex": {
      "limitId": "codex",
      "limitName": "Codex",
      "primary": {
        "usedPercent": 12,
        "windowDurationMins": 15,
        "resetsAt": 1787792400,
        "futureWindowField": true
      },
      "secondary": {
        "usedPercent": 34,
        "windowDurationMins": 60,
        "resetsAt": 1787796000
      },
      "futureBucketField": true
    },
    "codex_other": {
      "limitId": "codex_other",
      "limitName": null,
      "primary": {
        "usedPercent": 101,
        "windowDurationMins": 10080,
        "resetsAt": 1788397200
      },
      "secondary": null
    },
    "codex_third": {
      "limitId": "codex_third",
      "limitName": "Codex Third",
      "primary": {
        "usedPercent": 4,
        "windowDurationMins": 300,
        "resetsAt": 1787799600
      },
      "secondary": null
    }
  },
  "futureResponseField": true
}
```

- [x] **Step 2: Write failing parser tests**

Use literal expected values that do not call parser helpers.

```dart
test('parses every map bucket and preserves nullable window metadata', () {
  final snapshot = CodexRateLimitsSnapshot.parse(
    fixtureResult(),
    observedAt: DateTime.parse('2026-08-27T00:00:00Z'),
    sourceVersion: '0.150.0',
  );

  expect(snapshot.windows, hasLength(4));
  expect(snapshot.windows[2].bucketKey, 'codex_other');
  expect(snapshot.windows[2].windowSlot, QuotaWindowSlot.primary);
  expect(snapshot.windows[2].windowDurationMins, 10080);
  expect(snapshot.windows[3].bucketKey, 'codex_third');
});
```

Add separate tests for the fallback branch, an empty map fallback, a null fallback `limitId`, nullable window metadata, both selected windows null, a missing required fallback, an invalid fallback selected behind a valid map, a map-key mismatch, unknown fields, a non-finite or non-integral `usedPercent`, a finite integer above 100, a non-positive duration, and a weekly duration in `primary`.

- [x] **Step 3: Run the parser tests and verify the RED state**

```bash
cd packages/quota_core
dart test test/codex_rate_limits_snapshot_test.dart
```

Expected: Compilation fails because `CodexRateLimitsSnapshot` and `AccountQuotaWindowSnapshot` do not exist.

- [x] **Step 4: Add the provider-neutral account window model**

```dart
enum QuotaWindowSlot { primary, secondary }

final class AccountQuotaWindowSnapshot {
  const AccountQuotaWindowSnapshot({
    required this.provider,
    required this.bucketKey,
    required this.windowSlot,
    required this.usedPercent,
    required this.observedAt,
    this.limitId,
    this.limitName,
    this.windowDurationMins,
    this.resetsAt,
    this.sourceVersion,
  });

  final String provider;
  final String bucketKey;
  final String? limitId;
  final String? limitName;
  final QuotaWindowSlot windowSlot;
  final double usedPercent;
  final int? windowDurationMins;
  final DateTime? resetsAt;
  final DateTime observedAt;
  final String? sourceVersion;
}
```

- [x] **Step 5: Implement the minimum response parser**

The parser must validate the required fallback bucket before it selects the map branch.
The parser must reject a non-null map bucket `limitId` that differs from its map key.
The parser must create rows for non-null window objects even when both metadata fields are null.

```dart
final class CodexRateLimitsSnapshot {
  const CodexRateLimitsSnapshot._(this.windows);

  factory CodexRateLimitsSnapshot.parse(
    Map<String, Object?> result, {
    required DateTime observedAt,
    required String sourceVersion,
  }) {
    final fallback = _requiredBucket(result['rateLimits'], 'rateLimits');
    final fallbackLimitId = _optionalString(
      fallback['limitId'],
      'rateLimits.limitId',
    );
    final bucketMap = _optionalBucketMap(
      result['rateLimitsByLimitId'],
      'rateLimitsByLimitId',
    );
    final selected = bucketMap == null || bucketMap.isEmpty
        ? [(fallbackLimitId ?? '@fallback', fallback)]
        : bucketMap.entries.map((entry) => (entry.key, entry.value));
    return CodexRateLimitsSnapshot._(
      List.unmodifiable(
        selected.expand(
          (entry) => _parseBucket(
            bucketKey: entry.$1,
            bucket: entry.$2,
            isFallback: bucketMap == null || bucketMap.isEmpty,
            observedAt: observedAt,
            sourceVersion: sourceVersion,
          ),
        ),
      ),
    );
  }

  final List<AccountQuotaWindowSnapshot> windows;
}
```

Define these private helper contracts:

```plaintext
_requiredBucket(Object? value, String fieldName)
  -> Map<String, Object?>
_optionalBucketMap(Object? value, String fieldName)
  -> Map<String, Map<String, Object?>>?
_optionalString(Object? value, String fieldName)
  -> String?
_parseBucket(String bucketKey, Map<String, Object?> bucket, bool isFallback, DateTime observedAt, String sourceVersion)
  -> Iterable<AccountQuotaWindowSnapshot>
```

- [x] **Step 6: Run the focused tests and the complete package tests**

```bash
cd packages/quota_core
dart test test/codex_rate_limits_snapshot_test.dart
dart test
```

Expected: All parser tests and all existing Claude tests pass.

- [x] **Step 7: Commit the parser concern**

```bash
git add packages/quota_core/lib packages/quota_core/test
git commit -m "feat(core): parse Codex rate-limit snapshots"
```

### Task 3: Persist account quota windows in one SQLite transaction

**Files:**

- Create: `apps/connector/lib/src/sqlite_account_quota_window_store.dart`
- Modify: `apps/connector/lib/quota_connector.dart`
- Create: `apps/connector/test/sqlite_account_quota_window_store_test.dart`

**Interfaces:**

- Consumes: `Iterable<AccountQuotaWindowSnapshot>` from one response.
- Produces: `SqliteAccountQuotaWindowStore.open(String databasePath)`, `saveAll(Iterable<AccountQuotaWindowSnapshot> snapshots)`, and `close()`.

- [x] **Step 1: Write failing round-trip and rollback tests**

```dart
test('round trips nullable account quota fields', () {
  final store = SqliteAccountQuotaWindowStore.open(databasePath);
  store.saveAll([nullableWindowSnapshot]);

  final row = sqlite3.open(databasePath).select('''
    SELECT bucket_key, limit_id, window_duration_mins, resets_at_ms
    FROM account_quota_window_snapshots
  ''').single;

  expect(row['bucket_key'], '@fallback');
  expect(row['limit_id'], isNull);
  expect(row['window_duration_mins'], isNull);
  expect(row['resets_at_ms'], isNull);
});
```

Add a transaction test that passes the same primary-key row twice.
The second insert must fail and the table must contain zero rows.

- [x] **Step 2: Run the store tests and verify the RED state**

```bash
cd apps/connector
dart test test/sqlite_account_quota_window_store_test.dart
```

Expected: Compilation fails because `SqliteAccountQuotaWindowStore` does not exist.

- [x] **Step 3: Implement the account table and transaction**

Create the exact table and checks from the spec.
Use `BEGIN`, one parameterized `INSERT` per row, `COMMIT`, and `ROLLBACK` on every failure path.
Do not create or read the Claude installation secret.

```dart
void saveAll(Iterable<AccountQuotaWindowSnapshot> snapshots) {
  _database.execute('BEGIN');
  try {
    for (final snapshot in snapshots) {
      _database.execute(insertSql, valuesFor(snapshot));
    }
    _database.execute('COMMIT');
  } on Object {
    _database.execute('ROLLBACK');
    rethrow;
  }
}
```

- [x] **Step 4: Run the focused tests and the complete package tests**

```bash
cd apps/connector
dart test test/sqlite_account_quota_window_store_test.dart
dart test
```

Expected: The round-trip and rollback tests pass, and all existing connector tests pass.

- [x] **Step 5: Commit the storage concern**

```bash
git add apps/connector/lib apps/connector/test/sqlite_account_quota_window_store_test.dart
git commit -m "feat(connector): persist account quota windows"
```

### Task 4: Read the App Server with bounded process lifecycle

**Files:**

- Create: `apps/connector/lib/src/codex_app_server_rate_limits_client.dart`
- Create: `apps/connector/test/codex_app_server_rate_limits_client_test.dart`
- Create: `apps/connector/test/support/fake_codex_process.dart`

**Interfaces:**

- Consumes: An executable path, `CodexProcessLauncher`, observation clock, and `CodexAppServerTimeouts`.
- Produces: `CodexAppServerRateLimitsClient.read()` returning normalized windows or throwing `CodexCaptureFailure(category)`.

```dart
abstract interface class CodexProcessLauncher {
  Future<CodexProcessHandle> start(
    String executable,
    List<String> arguments,
  );
}

abstract interface class CodexProcessHandle {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  void writeLine(String line);
  Future<void> closeStdin();
  bool terminate();
  bool forceKill();
}

final class CodexAppServerTimeouts {
  const CodexAppServerTimeouts({
    this.version = const Duration(seconds: 5),
    this.initialize = const Duration(seconds: 10),
    this.rateLimitsRead = const Duration(seconds: 30),
    this.gracefulShutdown = const Duration(seconds: 2),
    this.terminateGrace = const Duration(seconds: 2),
  });

  final Duration version;
  final Duration initialize;
  final Duration rateLimitsRead;
  final Duration gracefulShutdown;
  final Duration terminateGrace;
}
```

- [x] **Step 1: Write the failing handshake and response tests**

Use a deterministic fake process that returns the version process first and the App Server process second.
Assert normalized windows and recorded client lines, not the existence of the fake itself.

```dart
expect(appServer.receivedLines, [
  jsonEncode(initializeRequest),
  jsonEncode(initializedNotification),
  jsonEncode(rateLimitsReadRequest),
]);
expect(result.single.bucketKey, 'codex');
```

Add separate tests for version mismatch, malformed JSON, initialize error, read error, premature exit, initialize timeout, read timeout, standard error draining, graceful exit, terminate escalation, and force-kill escalation.
The version mismatch test must prove that the launcher starts only the version process.

- [x] **Step 2: Run the client tests and verify the RED state**

```bash
cd apps/connector
dart test test/codex_app_server_rate_limits_client_test.dart
```

Expected: Compilation fails because the client and process interfaces do not exist.

- [x] **Step 3: Implement version verification and the JSONL handshake**

Start every standard output and standard error consumer before awaiting process exit.
Use `StreamIterator<String>` for newline-delimited standard output.
Decode standard output as strict UTF-8.
Match response identifiers and ignore notification objects that have no identifier.
Resolve the production executable once and reuse that exact absolute symlink-resolved path for both `--version` and `app-server`.
Map malformed protocol data to `app_server_protocol_invalid` and parser failures to `codex_contract_invalid`.
Obtain `observedAt` from the injected clock after validating the matching read response envelope and immediately before calling the parser.
Map version, start, initialize, read, protocol, contract, and shutdown failures to the exact category names in the spec.

```plaintext
codex_not_found
codex_version_failed
codex_version_timed_out
codex_version_mismatch
app_server_start_failed
app_server_initialize_failed
app_server_rate_limits_read_failed
app_server_protocol_invalid
codex_contract_invalid
app_server_shutdown_failed
```

- [x] **Step 4: Implement bounded shutdown escalation**

```plaintext
close stdin -> wait 2 seconds -> terminate -> wait 2 seconds -> force kill
```

After force-kill, await the owned process exit before returning.
Never target a process that the launcher did not return.
Treat exit during the terminate grace period as successful cleanup.
Give `app_server_shutdown_failed` precedence when an operation failure and an unclean shutdown occur together.

- [x] **Step 5: Run the focused tests and the complete package tests**

```bash
cd apps/connector
dart test test/codex_app_server_rate_limits_client_test.dart
dart test
```

Expected: All lifecycle cases pass without a resident fake process, and all existing connector tests pass.

- [x] **Step 6: Commit the App Server client concern**

```bash
git add apps/connector/lib/src/codex_app_server_rate_limits_client.dart apps/connector/test/codex_app_server_rate_limits_client_test.dart apps/connector/test/support/fake_codex_process.dart
git commit -m "feat(connector): read Codex App Server quotas"
```

### Task 5: Add the one-shot capture command

**Files:**

- Create: `apps/connector/lib/src/capture_codex_rate_limits_command.dart`
- Modify: `apps/connector/bin/quota_connector.dart`
- Modify: `apps/connector/lib/quota_connector.dart`
- Create: `apps/connector/test/capture_codex_rate_limits_command_test.dart`
- Create: `apps/connector/test/capture_codex_rate_limits_cli_test.dart`

**Interfaces:**

- Consumes: `capture-codex-rate-limits --database <absolute-path>`.
- Produces: JSON acknowledgement with `accepted`, `provider`, `persistedRows`, and `sourceVersion`, or one stable error category.

- [x] **Step 1: Write failing command tests**

Test an invalid database argument, a successful multi-row capture, a successful zero-row capture, a version mismatch with no database file, a contract failure with no database file, and a SQLite failure.

```dart
expect(result.payload, {
  'accepted': true,
  'provider': 'codex',
  'persistedRows': 3,
  'sourceVersion': '0.150.0',
});
```

- [x] **Step 2: Run the command tests and verify the RED state**

```bash
cd apps/connector
dart test test/capture_codex_rate_limits_command_test.dart
```

Expected: Compilation fails because `CaptureCodexRateLimitsCommand` does not exist.

- [x] **Step 3: Implement the command and CLI routing**

Parse one absolute database path.
Call the App Server client before opening SQLite.
Open the account store only after a valid normalized response exists.
Print no raw response or standard error content.

- [x] **Step 4: Write and run the process-level CLI test**

Create a temporary executable named `codex` that implements the version and App Server modes.
Prepend its directory to `PATH` only for the child CLI test process.
Assert the JSON acknowledgement and query only `account_quota_window_snapshots` columns.

```bash
cd apps/connector
dart test test/capture_codex_rate_limits_cli_test.dart
```

Expected: The command exits with code 0 and the database contains the normalized rows.

- [x] **Step 5: Run the real one-shot capture against `0.150.0`**

Use a new temporary database path.
Run `capture-codex-rate-limits` once.
Inspect only row count, `provider`, `window_slot`, metadata nullability, and source version.
Do not print percentages, timestamps, labels, raw identifiers, raw responses, or standard error payloads.

```bash
capture_directory=$(mktemp -d)
database_path="$capture_directory/quota.sqlite"
dart run apps/connector/bin/quota_connector.dart \
  capture-codex-rate-limits \
  --database "$database_path"
```

Expected: Exit code 0, a privacy-minimal acknowledgement, and no owned `codex app-server` process after exit.

- [x] **Step 6: Commit the command concern**

```bash
git add apps/connector/bin/quota_connector.dart apps/connector/lib apps/connector/test
git commit -m "feat(connector): capture Codex quota windows"
```

### Task 6: Run final verification

**Files:**

- Verify only.
- Do not change unrelated files.

**Interfaces:**

- Consumes: The completed branch.
- Produces: Fresh evidence for formatting, analysis, behavior, documentation, privacy, and process cleanup.

- [x] **Step 1: Format and prove that formatting is stable**

```bash
dart format packages/quota_core/lib packages/quota_core/test apps/connector/bin apps/connector/lib apps/connector/test
dart format --output=none --set-exit-if-changed packages/quota_core/lib packages/quota_core/test apps/connector/bin apps/connector/lib apps/connector/test
```

- [x] **Step 2: Analyze and test both Dart packages**

```bash
(cd packages/quota_core && dart analyze && dart test)
(cd apps/connector && dart analyze && dart test)
```

- [x] **Step 3: Verify unaffected Node behavior and repository text**

```bash
node --check apps/connector/bin/claude_statusline_passthrough.cjs
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
git ls-files -z | xargs -0 cspell --no-gitignore
git diff --check
```

- [x] **Step 4: Verify privacy and Git scope**

```bash
git status --short
git diff main...HEAD --stat
git diff main...HEAD --name-only
```

Expected: The diff contains only the schema evidence, amended spec and plan, Codex account quota implementation, tests, and explicit exports.

- [x] **Step 5: Verify the exact branch head without pushing**

```bash
git log -1 --format='%h %s'
git status --porcelain
```

Expected: The working tree is clean and no push has occurred.
