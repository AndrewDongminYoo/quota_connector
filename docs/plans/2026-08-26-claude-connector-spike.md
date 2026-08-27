# Claude Connector Spike Implementation Plan

> **For agentic workers:** Execute this plan inline, one test-first task at a time.

**Goal:** Build and verify a clean-room Dart CLI that stores privacy-minimal Claude status-line quota snapshots in SQLite.

**Architecture:** `quota_core` owns JSON normalization and session-key derivation contracts.
`quota_connector` owns SQLite schema creation, persistence, and the stdin CLI boundary.
The first milestone has no daemon, socket, network, launcher, mobile client, or mutation of existing agent configuration.

**Tech Stack:** Dart 3.13 workspace, `package:test`, `package:crypto`, and `package:sqlite3`.

**Spec:** `docs/specs/2026-08-26-claude-connector-spike.md`

## Global constraints

- Never copy or adapt Agent Cat Connectors code, schemas, fixtures, scripts, or product-specific endpoints.
- Never persist a raw session ID or other excluded data in the spec privacy contract.
- Write and run a failing behavioral test before each production Dart implementation step.
- Do not modify `~/.claude`, `~/.codex`, or `~/.agentcat`.
- Do not add Trunk configuration during this spike.
- Do not commit, push, or install a launch agent unless separately requested.

### Task 1: Create the Dart workspace manifests

**Files:**

- Create: `pubspec.yaml`
- Create: `packages/quota_core/pubspec.yaml`
- Create: `apps/connector/pubspec.yaml`

**Produces:** A Dart workspace in which `apps/connector` depends on the local `quota_core` package, uses `crypto` for HMAC-SHA256, `sqlite3` for the database, and `test` for behavior tests.

- [x] Create the workspace manifests with a Dart SDK floor of `3.13.0`.
- [x] Add `crypto` only to `quota_core` and `sqlite3` only to `apps/connector`.
- [x] Run `dart pub get` from the repository root.
- [x] Verify with `dart pub workspace list`.

### Task 2: Normalize Claude snapshots in `quota_core`

**Files:**

- Create: `packages/quota_core/test/claude_statusline_snapshot_test.dart`
- Create: `packages/quota_core/lib/quota_core.dart`
- Create: `packages/quota_core/lib/src/claude_statusline_snapshot.dart`

**Consumes:** A JSON-decoded Claude status-line event.

**Produces:** `ClaudeStatuslineSnapshot.parse(Map<String, Object?> event, DateTime observedAt, List<int> installationSecret)`.

- [x] Write a failing test that expects a valid fixture to preserve percentage and reset time while replacing `session_id` with a known HMAC-SHA256 digest.
- [x] Run `dart test test/claude_statusline_snapshot_test.dart` and verify that it fails because the package API does not exist.
- [x] Implement immutable snapshot and quota-window values with strict percentage validation and ISO-8601 parsing.
- [x] Run the same test and verify it passes.
- [x] Write and run a failing test for missing quota windows and a failing test for an invalid percentage.
- [x] Implement only the null-window and validation behavior required by those tests.
- [x] Run `dart test` in `packages/quota_core`.

### Task 3: Persist snapshots in `quota_connector`

**Files:**

- Create: `apps/connector/test/sqlite_quota_snapshot_store_test.dart`
- Create: `apps/connector/lib/src/sqlite_quota_snapshot_store.dart`

**Consumes:** `ClaudeStatuslineSnapshot` values from `quota_core`.

**Produces:** `SqliteQuotaSnapshotStore.open(String databasePath)` and `save(ClaudeStatuslineSnapshot snapshot)`.

- [x] Write a failing integration test that saves a fixed snapshot to a temporary database and queries the actual SQLite row.
- [x] Run `dart test test/sqlite_quota_snapshot_store_test.dart` and verify it fails because the store API does not exist.
- [x] Implement schema creation and parameterized insert operations.
- [x] Keep the storage surface write-only; use direct SQLite queries from tests rather than a production-only test read API.
- [x] Run the storage test and verify it passes.
- [x] Query a fixture database with the system `sqlite3` executable and verify that the raw session ID literal is absent.

### Task 4: Add the stdin CLI boundary

**Files:**

- Create: `apps/connector/test/ingest_claude_statusline_cli_test.dart`
- Create: `apps/connector/bin/quota_connector.dart`
- Create: `apps/connector/lib/src/ingest_claude_statusline_command.dart`
- Create: `apps/connector/test/fixtures/claude_statusline_quota.json`

**Consumes:** One raw Claude status-line JSON document over standard input and an explicit database path.

**Produces:** `dart run bin/quota_connector.dart ingest-claude-statusline --database <absolute-path>` with JSON acknowledgement output.

- [x] Write a failing process test that feeds the fixture to the command and expects `accepted: true`, provider `claude`, and a created database row.
- [x] Run the process test and verify it fails because the executable does not exist.
- [x] Implement minimal argument parsing, stdin decoding, installation-secret loading or creation, snapshot normalization, storage, and JSON acknowledgement.
- [x] Write and run a failing process test for malformed JSON with a non-zero exit code.
- [x] Implement only the error response required for malformed JSON.
- [x] Run `dart test` in `apps/connector`.

### Task 5: Run the spike verification matrix

**Files:**

- Modify: `README.md`

**Produces:** Reproducible commands and observed evidence for the local-only connector spike.

- [x] Run `dart test` in both packages.
- [x] Run the CLI against the fixture with a temporary database outside the repository.
- [x] Inspect the `quota_snapshots` row using a parameter-free `sqlite3` select and verify normalized values and HMAC session key only.
- [x] Inspect `git status --short` and confirm that this implementation issued writes only to this repository and its temporary verification database.
- [x] Record the exact verification commands and their outcomes in `README.md`.

## Plan self-review

The plan covers every spike acceptance criterion in `docs/specs/2026-08-26-claude-connector-spike.md`.
The plan deliberately excludes the independent Codex, lifecycle, daemon, relay, and mobile subsystems.
All named production interfaces are introduced by the task that implements them.
