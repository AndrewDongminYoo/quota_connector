# Provider Status Capture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Poll both providers' public `components.json` every five minutes, store the watched components, export them under `service` in a version-2 document, and render one attribution line per provider in the app.

**Architecture:** A feed client fetches and filters one provider's components and throws a categorized failure; a store writes the poll attempt and its components in one transaction under the same `complete`/`error_category` invariant the Codex tables use; the client-state reader attaches the latest poll to each provider entry; the Flutter app parses the new field and picks one line by a fixed rule order.

**Tech Stack:** Dart 3.13 with `dart:io`'s `HttpClient` (no new dependency), `sqlite3` 3.5.2, `package:test`, Flutter with `flutter_test`.

**Spec:** `docs/specs/2026-09-04-provider-status-capture.md`

## Global Constraints

- Write a failing behavioral test before production Dart code (`AGENTS.md`).
- Dart commands run per package: `cd apps/connector && dart analyze && dart test`, `cd apps/mobile && flutter analyze && flutter test`. The connector suite is flaky in parallel, so run it with `dart test -j 1`.
- CI runs `dart format --output=none --set-exit-if-changed` over `packages/quota_core/{lib,test}` and `apps/connector/{bin,lib,test}`, and cspell over every tracked file. Run `dart format` on every Dart file you touch and `cspell --no-progress --no-gitignore <file>` on every doc you touch.
- Never persist or transmit prompt text, source code, repository names, absolute working paths, OAuth credentials, or raw session IDs. The feed request carries no credential, no cookie, no identifier, and no header beyond what `dart:io` sends.
- Poll status values are exactly `complete`, `degraded`, `failed`; `complete` holds exactly when `error_category` is null, enforced in the store, the SQL `CHECK`, and the reader.
- Failure categories are exactly `status_feed_unreachable`, `status_feed_http_error`, `status_feed_malformed`, `watched_component_missing`.
- Feed URLs: `https://status.openai.com/api/v2/components.json` for `codex`, `https://status.claude.com/api/v2/components.json` for `claude`.
- Watched components: `codex` → `Codex API`, `CLI`; `claude` → `Claude Code`, `Claude API (api.anthropic.com)`.
- Timeouts: 5-second connection, 10-second overall deadline per provider. No retry inside a run.
- `schemaVersion` becomes 2 on both sides in one commit.
- Commit messages go through a scratchpad file and `git commit -F <absolute path>`; no session URL trailer, no Co-Author line.
- The deployable is a CLI bundle from `dart build cli`, never `dart compile exe`; replacing the installed bundle requires re-registering every LaunchAgent that runs it.
- Every write to this machine outside the repository (bundle replacement, LaunchAgent registration) is announced in one line before it runs.

---

## File structure

| File                                                            | Responsibility                                                                                |
| --------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| `apps/connector/lib/src/provider_status_feed_client.dart`       | Feed URLs, watched names, the poll value type, the failure type, HTTP fetch, parse and filter |
| `apps/connector/lib/src/sqlite_provider_status_store.dart`      | The two tables and the invariant on write                                                     |
| `apps/connector/lib/src/capture_provider_status_command.dart`   | Option parsing, polling both providers, exit code and payload                                 |
| `apps/connector/lib/src/sqlite_client_state_reader.dart`        | `service` on each provider entry, `schemaVersion` 2, the invariant on read                    |
| `apps/connector/bin/quota_connector.dart`                       | Dispatch `capture-provider-status`                                                            |
| `apps/connector/lib/quota_connector.dart`                       | Export the three new files                                                                    |
| `apps/mobile/lib/src/quota_state.dart`                          | `QuotaService`, `QuotaComponent`, version gate at 2                                           |
| `apps/mobile/lib/src/quota_screen.dart`                         | The service line                                                                              |
| `README.md`                                                     | Scope paragraph, command section, fourth LaunchAgent                                          |
| `docs/notes/2026-09-04-provider-status-capture-verification.md` | One real poll through the scheduled command                                                   |

---

### Task 1: Feed client

**Files:**

- Create: `apps/connector/lib/src/provider_status_feed_client.dart`
- Test: `apps/connector/test/provider_status_feed_client_test.dart`

**Interfaces:**

- Produces:
  - `const Map<String, String> providerStatusFeeds` keyed `codex`, `claude`
  - `const Map<String, List<String>> watchedProviderComponents` keyed the same
  - `enum ProviderStatusPollStatus { complete, degraded, failed }`
  - `typedef ProviderStatusComponent = ({String name, String status})`
  - `final class ProviderStatusPoll { String provider; DateTime observedAt; ProviderStatusPollStatus status; String? errorCategory; List<ProviderStatusComponent> components; }`
  - `final class ProviderStatusFailure implements Exception { String category; }`
  - `typedef ProviderStatusFetch = Future<String> Function(Uri url)`
  - `final class ProviderStatusFeedClient { ProviderStatusFeedClient({ProviderStatusFetch? fetch, DateTime Function()? clock}); Future<ProviderStatusPoll> read(String provider); }`
  - `Future<String> fetchProviderStatusFeed(Uri url, {Duration connectionTimeout, Duration deadline})` — the default fetch

- [ ] **Step 1: Write the failing tests**

```dart
import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.parse('2026-09-04T01:00:00Z');

  test('keeps the watched components and drops the rest', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({
        'Images': 'operational',
        'Codex API': 'degraded_performance',
        'CLI': 'degraded_performance',
      }),
      clock: () => now,
    );

    final poll = await client.read('codex');

    expect(poll.provider, 'codex');
    expect(poll.observedAt, now);
    expect(poll.status, ProviderStatusPollStatus.complete);
    expect(poll.errorCategory, isNull);
    expect(poll.components, [
      (name: 'Codex API', status: 'degraded_performance'),
      (name: 'CLI', status: 'degraded_performance'),
    ]);
  });

  test('fetches the feed of the provider it was asked for', () async {
    final requested = <Uri>[];
    final client = ProviderStatusFeedClient(
      fetch: (url) async {
        requested.add(url);
        return _feed({
          'Claude Code': 'operational',
          'Claude API (api.anthropic.com)': 'operational',
        });
      },
      clock: () => now,
    );

    await client.read('claude');

    expect(requested, [
      Uri.parse('https://status.claude.com/api/v2/components.json'),
    ]);
  });

  test('reports a missing watched component as degraded', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({'Codex API': 'operational'}),
      clock: () => now,
    );

    final poll = await client.read('codex');

    expect(poll.status, ProviderStatusPollStatus.degraded);
    expect(poll.errorCategory, 'watched_component_missing');
    expect(poll.components, [(name: 'Codex API', status: 'operational')]);
  });

  test('stores a status outside the documented set unchanged', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({
        'Codex API': 'brownout',
        'CLI': 'operational',
      }),
      clock: () => now,
    );

    final poll = await client.read('codex');

    expect(poll.components.first.status, 'brownout');
  });

  test('passes a fetch failure through with its category', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async =>
          throw const ProviderStatusFailure('status_feed_unreachable'),
      clock: () => now,
    );

    await expectLater(
      client.read('codex'),
      throwsA(
        isA<ProviderStatusFailure>().having(
          (failure) => failure.category,
          'category',
          'status_feed_unreachable',
        ),
      ),
    );
  });

  test('classifies a body that is not JSON as malformed', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => '<!DOCTYPE html><html></html>',
      clock: () => now,
    );

    await expectLater(client.read('codex'), _throwsCategory('status_feed_malformed'));
  });

  test('classifies JSON without a components list as malformed', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => '{"page":{"name":"OpenAI"}}',
      clock: () => now,
    );

    await expectLater(client.read('codex'), _throwsCategory('status_feed_malformed'));
  });

  test('classifies a component without a status string as malformed', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => '{"components":[{"name":"Codex API","status":3}]}',
      clock: () => now,
    );

    await expectLater(client.read('codex'), _throwsCategory('status_feed_malformed'));
  });

  test('rejects a provider it has no feed for', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({}),
      clock: () => now,
    );

    expect(() => client.read('gemini'), throwsArgumentError);
  });
}

Matcher _throwsCategory(String category) => throwsA(
  isA<ProviderStatusFailure>().having(
    (failure) => failure.category,
    'category',
    category,
  ),
);

/// A Statuspage components response carrying the given names and statuses,
/// with the unrelated fields a real response also carries.
String _feed(Map<String, String> statuses) {
  final components = statuses.entries
      .map(
        (entry) =>
            '{"id":"x","name":"${entry.key}","status":"${entry.value}",'
            '"created_at":"2026-01-01T00:00:00Z","position":1}',
      )
      .join(',');
  return '{"components":[$components]}';
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd apps/connector && dart test test/provider_status_feed_client_test.dart`
Expected: compile failure, `provider_status_feed_client.dart` not found.

- [ ] **Step 3: Write the client**

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Where each provider publishes its component statuses.
///
/// `status.anthropic.com` answers 301 to `status.claude.com`; the Claude host
/// is used directly so no poll depends on the redirect.
const providerStatusFeeds = <String, String>{
  'codex': 'https://status.openai.com/api/v2/components.json',
  'claude': 'https://status.claude.com/api/v2/components.json',
};

/// The components each capture depends on, matched by exact name.
///
/// Names rather than ids because names are what the status page shows and
/// what a person would search for; both providers' ids are opaque.
const watchedProviderComponents = <String, List<String>>{
  'codex': ['Codex API', 'CLI'],
  'claude': ['Claude Code', 'Claude API (api.anthropic.com)'],
};

enum ProviderStatusPollStatus { complete, degraded, failed }

typedef ProviderStatusComponent = ({String name, String status});

/// One poll of one provider's feed.
final class ProviderStatusPoll {
  const ProviderStatusPoll({
    required this.provider,
    required this.observedAt,
    required this.status,
    required this.errorCategory,
    required this.components,
  });

  final String provider;
  final DateTime observedAt;
  final ProviderStatusPollStatus status;
  final String? errorCategory;
  final List<ProviderStatusComponent> components;
}

/// A poll that produced no components, under one of the spec's categories.
final class ProviderStatusFailure implements Exception {
  const ProviderStatusFailure(this.category);

  final String category;

  @override
  String toString() => 'ProviderStatusFailure($category)';
}

/// Returns the response body for a 200, or throws [ProviderStatusFailure].
typedef ProviderStatusFetch = Future<String> Function(Uri url);

final class ProviderStatusFeedClient {
  ProviderStatusFeedClient({ProviderStatusFetch? fetch, DateTime Function()? clock})
    : _fetch = fetch ?? fetchProviderStatusFeed,
      _clock = clock ?? _utcNow;

  final ProviderStatusFetch _fetch;
  final DateTime Function() _clock;

  Future<ProviderStatusPoll> read(String provider) async {
    final feed = providerStatusFeeds[provider];
    final watched = watchedProviderComponents[provider];
    if (feed == null || watched == null) {
      throw ArgumentError.value(provider, 'provider', 'has no status feed');
    }

    final body = await _fetch(Uri.parse(feed));
    final observedAt = _clock().toUtc();
    final published = _parseComponents(body);

    // The first component carrying a watched name wins; a status page may
    // list a name twice, and the watched names are not among those.
    final found = <ProviderStatusComponent>[];
    for (final name in watched) {
      for (final component in published) {
        if (component.name == name) {
          found.add(component);
          break;
        }
      }
    }

    final missing = found.length < watched.length;
    return ProviderStatusPoll(
      provider: provider,
      observedAt: observedAt,
      status: missing
          ? ProviderStatusPollStatus.degraded
          : ProviderStatusPollStatus.complete,
      errorCategory: missing ? 'watched_component_missing' : null,
      components: found,
    );
  }
}

/// Every component the feed published, or a malformed failure.
///
/// A status value outside Statuspage's documented set is kept as sent: a new
/// status is information, and refusing it would discard the poll that carried
/// it.
List<ProviderStatusComponent> _parseComponents(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const ProviderStatusFailure('status_feed_malformed');
  }
  if (decoded is! Map || decoded['components'] is! List) {
    throw const ProviderStatusFailure('status_feed_malformed');
  }
  final components = <ProviderStatusComponent>[];
  for (final entry in decoded['components'] as List) {
    if (entry is! Map) {
      throw const ProviderStatusFailure('status_feed_malformed');
    }
    final name = entry['name'];
    final status = entry['status'];
    if (name is! String || status is! String) {
      throw const ProviderStatusFailure('status_feed_malformed');
    }
    components.add((name: name, status: status));
  }
  return components;
}

/// The default fetch: one anonymous GET through `dart:io`.
///
/// `HttpClient` follows redirects by default, which was verified against the
/// old `status.anthropic.com` host on 2026-09-04. Nothing is added to the
/// request: no credential, no cookie, no header beyond what `dart:io` sends.
Future<String> fetchProviderStatusFeed(
  Uri url, {
  Duration connectionTimeout = const Duration(seconds: 5),
  Duration deadline = const Duration(seconds: 10),
}) async {
  final client = HttpClient()..connectionTimeout = connectionTimeout;
  try {
    return await _get(client, url).timeout(deadline);
  } on ProviderStatusFailure {
    rethrow;
  } on TimeoutException {
    throw const ProviderStatusFailure('status_feed_unreachable');
  } on IOException {
    // SocketException, HandshakeException, HttpException, and the connection
    // timeout all arrive here.
    throw const ProviderStatusFailure('status_feed_unreachable');
  } finally {
    client.close(force: true);
  }
}

Future<String> _get(HttpClient client, Uri url) async {
  final request = await client.getUrl(url);
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    throw const ProviderStatusFailure('status_feed_http_error');
  }
  return response.transform(utf8.decoder).join();
}

DateTime _utcNow() => DateTime.now().toUtc();
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd apps/connector && dart format lib/src/provider_status_feed_client.dart test/provider_status_feed_client_test.dart && dart analyze && dart test test/provider_status_feed_client_test.dart`
Expected: 9 tests pass, analyzer clean.

- [ ] **Step 5: Commit**

Write the message to the scratchpad and commit:

```sh
git add apps/connector/lib/src/provider_status_feed_client.dart apps/connector/test/provider_status_feed_client_test.dart
git commit -F <scratchpad>/commit-task1.txt
```

Message: `feat(connector): read a provider's status feed into watched components`

---

### Task 2: Status store

**Files:**

- Create: `apps/connector/lib/src/sqlite_provider_status_store.dart`
- Test: `apps/connector/test/sqlite_provider_status_store_test.dart`

**Interfaces:**

- Consumes: `ProviderStatusPoll`, `ProviderStatusPollStatus`, `ProviderStatusComponent` from Task 1.
- Produces: `final class SqliteProviderStatusStore { static SqliteProviderStatusStore open(String databasePath); void savePoll(ProviderStatusPoll poll); void saveFailure({required String provider, required DateTime observedAt, required String errorCategory}); void close(); }`

- [ ] **Step 1: Write the failing tests**

```dart
import 'dart:io';

import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:quota_connector/src/sqlite_provider_status_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;
  final observedAt = DateTime.parse('2026-09-04T01:00:00Z');

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'provider-status-store-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('writes the attempt and one row per component', () {
    final store = SqliteProviderStatusStore.open(databasePath);
    addTearDown(store.close);

    store.savePoll(
      ProviderStatusPoll(
        provider: 'codex',
        observedAt: observedAt,
        status: ProviderStatusPollStatus.complete,
        errorCategory: null,
        components: const [
          (name: 'Codex API', status: 'degraded_performance'),
          (name: 'CLI', status: 'operational'),
        ],
      ),
    );

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final attempt = database.select('''
      SELECT provider, observed_at_ms, status, error_category
      FROM provider_status_poll_attempts
    ''').single;
    expect(attempt['provider'], 'codex');
    expect(attempt['observed_at_ms'], observedAt.millisecondsSinceEpoch);
    expect(attempt['status'], 'complete');
    expect(attempt['error_category'], isNull);

    final components = database.select('''
      SELECT provider, observed_at_ms, component_name, component_status
      FROM provider_status_component_snapshots
      ORDER BY component_name
    ''');
    expect(components, hasLength(2));
    expect(components.first['component_name'], 'CLI');
    expect(components.first['component_status'], 'operational');
    expect(components.last['component_name'], 'Codex API');
    expect(components.last['component_status'], 'degraded_performance');
    expect(components.last['observed_at_ms'], observedAt.millisecondsSinceEpoch);
  });

  test('writes a degraded poll with the components it found', () {
    final store = SqliteProviderStatusStore.open(databasePath);
    addTearDown(store.close);

    store.savePoll(
      ProviderStatusPoll(
        provider: 'codex',
        observedAt: observedAt,
        status: ProviderStatusPollStatus.degraded,
        errorCategory: 'watched_component_missing',
        components: const [(name: 'Codex API', status: 'operational')],
      ),
    );

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final attempt = database.select('''
      SELECT status, error_category FROM provider_status_poll_attempts
    ''').single;
    expect(attempt['status'], 'degraded');
    expect(attempt['error_category'], 'watched_component_missing');
    final count = database.select('''
      SELECT count(*) AS count FROM provider_status_component_snapshots
    ''').single['count'];
    expect(count, 1);
  });

  test('writes a failure as an attempt row alone', () {
    final store = SqliteProviderStatusStore.open(databasePath);
    addTearDown(store.close);

    store.saveFailure(
      provider: 'claude',
      observedAt: observedAt,
      errorCategory: 'status_feed_http_error',
    );

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final attempt = database.select('''
      SELECT provider, status, error_category FROM provider_status_poll_attempts
    ''').single;
    expect(attempt['provider'], 'claude');
    expect(attempt['status'], 'failed');
    expect(attempt['error_category'], 'status_feed_http_error');
    final count = database.select('''
      SELECT count(*) AS count FROM provider_status_component_snapshots
    ''').single['count'];
    expect(count, 0);
  });

  test('rejects a complete poll carrying an error category', () {
    final store = SqliteProviderStatusStore.open(databasePath);
    addTearDown(store.close);

    expect(
      () => store.savePoll(
        ProviderStatusPoll(
          provider: 'codex',
          observedAt: observedAt,
          status: ProviderStatusPollStatus.complete,
          errorCategory: 'watched_component_missing',
          components: const [],
        ),
      ),
      throwsArgumentError,
    );
  });

  test('rejects a degraded poll without an error category', () {
    final store = SqliteProviderStatusStore.open(databasePath);
    addTearDown(store.close);

    expect(
      () => store.savePoll(
        ProviderStatusPoll(
          provider: 'codex',
          observedAt: observedAt,
          status: ProviderStatusPollStatus.degraded,
          errorCategory: null,
          components: const [],
        ),
      ),
      throwsArgumentError,
    );
  });

  test('the schema itself refuses an inconsistent row', () {
    SqliteProviderStatusStore.open(databasePath).close();

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    expect(
      () => database.execute(
        '''
        INSERT INTO provider_status_poll_attempts
          (provider, observed_at_ms, status, error_category)
        VALUES ('codex', 1, 'failed', NULL)
      ''',
      ),
      throwsA(isA<SqliteException>()),
    );
  });

  test('opens twice against the same file without failing', () {
    SqliteProviderStatusStore.open(databasePath).close();
    SqliteProviderStatusStore.open(databasePath).close();
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd apps/connector && dart test test/sqlite_provider_status_store_test.dart`
Expected: compile failure, `sqlite_provider_status_store.dart` not found.

- [ ] **Step 3: Write the store**

```dart
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'provider_status_feed_client.dart';

/// The provider status tables, alongside the quota tables in the same file.
///
/// `complete` holds exactly when `error_category` is null. The invariant is
/// enforced here, in the `CHECK` constraint, and in the client-state reader,
/// exactly as it is for Codex captures.
final class SqliteProviderStatusStore {
  SqliteProviderStatusStore._(this._database);

  final Database _database;

  static SqliteProviderStatusStore open(String databasePath) {
    File(databasePath).parent.createSync(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('PRAGMA busy_timeout = 100');
    database.execute('''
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
      )
    ''');
    database.execute('''
      CREATE TABLE IF NOT EXISTS provider_status_component_snapshots (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        component_name TEXT NOT NULL,
        component_status TEXT NOT NULL,

        PRIMARY KEY (provider, observed_at_ms, component_name)
      )
    ''');
    return SqliteProviderStatusStore._(database);
  }

  void savePoll(ProviderStatusPoll poll) {
    _save(
      provider: poll.provider,
      observedAt: poll.observedAt,
      status: poll.status,
      errorCategory: poll.errorCategory,
      components: poll.components,
    );
  }

  void saveFailure({
    required String provider,
    required DateTime observedAt,
    required String errorCategory,
  }) {
    _save(
      provider: provider,
      observedAt: observedAt,
      status: ProviderStatusPollStatus.failed,
      errorCategory: errorCategory,
      components: const [],
    );
  }

  void _save({
    required String provider,
    required DateTime observedAt,
    required ProviderStatusPollStatus status,
    required String? errorCategory,
    required List<ProviderStatusComponent> components,
  }) {
    if ((status == ProviderStatusPollStatus.complete) !=
        (errorCategory == null)) {
      throw ArgumentError.value(
        errorCategory,
        'errorCategory',
        'must be null only for complete polls',
      );
    }
    final observedAtMs = observedAt.toUtc().millisecondsSinceEpoch;
    _database.execute('BEGIN');
    try {
      _database.execute(
        '''
          INSERT INTO provider_status_poll_attempts (
            provider, observed_at_ms, status, error_category
          ) VALUES (?, ?, ?, ?)
        ''',
        [provider, observedAtMs, status.name, errorCategory],
      );
      for (final component in components) {
        _database.execute(
          '''
            INSERT INTO provider_status_component_snapshots (
              provider, observed_at_ms, component_name, component_status
            ) VALUES (?, ?, ?, ?)
          ''',
          [provider, observedAtMs, component.name, component.status],
        );
      }
      _database.execute('COMMIT');
    } catch (_) {
      _database.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() => _database.close();
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd apps/connector && dart format lib/src/sqlite_provider_status_store.dart test/sqlite_provider_status_store_test.dart && dart analyze && dart test test/sqlite_provider_status_store_test.dart`
Expected: 7 tests pass.

- [ ] **Step 5: Commit**

```sh
git add apps/connector/lib/src/sqlite_provider_status_store.dart apps/connector/test/sqlite_provider_status_store_test.dart
git commit -F <scratchpad>/commit-task2.txt
```

Message: `feat(connector): store provider status polls under the capture invariant`

---

### Task 3: Command and dispatch

**Files:**

- Create: `apps/connector/lib/src/capture_provider_status_command.dart`
- Modify: `apps/connector/bin/quota_connector.dart` (add a dispatch block before the `unsupported_command` fallback)
- Modify: `apps/connector/lib/quota_connector.dart` (three exports)
- Test: `apps/connector/test/capture_provider_status_command_test.dart`
- Test: `apps/connector/test/capture_provider_status_cli_test.dart`

**Interfaces:**

- Consumes: `ProviderStatusFeedClient`, `ProviderStatusPoll`, `ProviderStatusFailure`, `providerStatusFeeds` from Task 1; `SqliteProviderStatusStore` from Task 2.
- Produces: `typedef ProviderStatusRead = Future<ProviderStatusPoll> Function(String provider)`; `final class CaptureProviderStatusCommand { CaptureProviderStatusCommand({ProviderStatusRead? readStatus, DateTime Function()? clock}); Future<CaptureProviderStatusCommandResult> run(List<String> arguments); }`; `CaptureProviderStatusCommandResult { int exitCode; Map<String, Object?> payload; }`.

The payload is `{'accepted': <both complete>, 'providers': {'codex': {'status': ..., 'error': ...}, 'claude': {...}}}`. `accepted` is true and the exit code 0 only when both polls are `complete`.

- [ ] **Step 1: Write the failing command tests**

```dart
import 'dart:io';

import 'package:quota_connector/src/capture_provider_status_command.dart';
import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;
  final now = DateTime.parse('2026-09-04T01:00:00Z');

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'capture-provider-status-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('records both providers and exits 0 when both complete', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async => _complete(provider, now),
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', databasePath]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'providers': {
        'codex': {'status': 'complete', 'error': null},
        'claude': {'status': 'complete', 'error': null},
      },
    });

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT provider FROM provider_status_poll_attempts ORDER BY provider
    ''');
    expect(rows.map((row) => row['provider']), ['claude', 'codex']);
  });

  test('records the other provider when one fails, and exits 1', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async {
        if (provider == 'codex') {
          throw const ProviderStatusFailure('status_feed_http_error');
        }
        return _complete(provider, now);
      },
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', databasePath]);

    expect(result.exitCode, 1);
    expect(result.payload, {
      'accepted': false,
      'providers': {
        'codex': {'status': 'failed', 'error': 'status_feed_http_error'},
        'claude': {'status': 'complete', 'error': null},
      },
    });

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT provider, status, error_category, observed_at_ms
      FROM provider_status_poll_attempts ORDER BY provider
    ''');
    expect(rows, hasLength(2));
    expect(rows.last['provider'], 'codex');
    expect(rows.last['status'], 'failed');
    expect(rows.last['error_category'], 'status_feed_http_error');
    expect(rows.last['observed_at_ms'], now.millisecondsSinceEpoch);
  });

  test('exits 1 on a degraded poll', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async => ProviderStatusPoll(
        provider: provider,
        observedAt: now,
        status: ProviderStatusPollStatus.degraded,
        errorCategory: 'watched_component_missing',
        components: const [],
      ),
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', databasePath]);

    expect(result.exitCode, 1);
    expect(result.payload['accepted'], isFalse);
  });

  test('rejects a relative database path before fetching', () async {
    var fetched = false;
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async {
        fetched = true;
        return _complete(provider, now);
      },
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', 'relative.sqlite']);

    expect(result.exitCode, 64);
    expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
    expect(fetched, isFalse);
  });

  test('requires the JSON flag', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async => _complete(provider, now),
      clock: () => now,
    );

    final result = await command.run(['--database', databasePath]);

    expect(result.exitCode, 64);
  });
}

ProviderStatusPoll _complete(String provider, DateTime now) {
  return ProviderStatusPoll(
    provider: provider,
    observedAt: now,
    status: ProviderStatusPollStatus.complete,
    errorCategory: null,
    components: [
      for (final name in watchedProviderComponents[provider]!)
        (name: name, status: 'operational'),
    ],
  );
}
```

- [ ] **Step 2: Write the failing CLI test**

This proves the dispatcher wires the command without touching the network: a relative path is rejected before any fetch.

```dart
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('capture-provider-status is dispatched and validates its input', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'run',
      'bin/quota_connector.dart',
      'capture-provider-status',
      '--json',
      '--database',
      'relative.sqlite',
    ]);

    expect(result.exitCode, 64);
    expect(jsonDecode(result.stdout as String), {
      'accepted': false,
      'error': 'invalid_input',
    });
  });
}
```

Look at `test/inspect_latest_cli_test.dart` first and match how it launches the binary if it differs from `Platform.resolvedExecutable` with `run`; keep the assertion.

- [ ] **Step 3: Run both test files to verify they fail**

Run: `cd apps/connector && dart test test/capture_provider_status_command_test.dart test/capture_provider_status_cli_test.dart`
Expected: the command test fails to compile; the CLI test fails with `unsupported_command` and exit 64 mismatching the payload.

- [ ] **Step 4: Write the command**

```dart
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'provider_status_feed_client.dart';
import 'sqlite_provider_status_store.dart';

typedef ProviderStatusRead = Future<ProviderStatusPoll> Function(String provider);

/// Polls both providers' status feeds and records what each one said.
///
/// A failure on one provider does not prevent the other from being recorded,
/// and there is no retry inside a run: the next scheduled run is the retry,
/// and the failure is stored under its category so the pattern can be read.
final class CaptureProviderStatusCommand {
  CaptureProviderStatusCommand({
    ProviderStatusRead? readStatus,
    DateTime Function()? clock,
  }) : _readStatus = readStatus ?? ProviderStatusFeedClient().read,
       _clock = clock ?? _utcNow;

  final ProviderStatusRead _readStatus;
  final DateTime Function() _clock;

  Future<CaptureProviderStatusCommandResult> run(List<String> arguments) async {
    try {
      final options = _Options.parse(arguments);
      final store = SqliteProviderStatusStore.open(options.databasePath);
      try {
        final providers = <String, Map<String, Object?>>{};
        for (final provider in providerStatusFeeds.keys) {
          try {
            final poll = await _readStatus(provider);
            store.savePoll(poll);
            providers[provider] = {
              'status': poll.status.name,
              'error': poll.errorCategory,
            };
          } on ProviderStatusFailure catch (failure) {
            store.saveFailure(
              provider: provider,
              observedAt: _clock().toUtc(),
              errorCategory: failure.category,
            );
            providers[provider] = {
              'status': ProviderStatusPollStatus.failed.name,
              'error': failure.category,
            };
          }
        }
        final complete = providers.values.every(
          (entry) => entry['status'] == ProviderStatusPollStatus.complete.name,
        );
        return CaptureProviderStatusCommandResult._(complete ? 0 : 1, {
          'accepted': complete,
          'providers': providers,
        });
      } finally {
        store.close();
      }
    } on FormatException {
      return const CaptureProviderStatusCommandResult.invalidInput();
    } on FileSystemException {
      return const CaptureProviderStatusCommandResult.persistenceFailure();
    } on SqliteException {
      return const CaptureProviderStatusCommandResult.persistenceFailure();
    }
  }
}

final class CaptureProviderStatusCommandResult {
  const CaptureProviderStatusCommandResult._(this.exitCode, this.payload);

  const CaptureProviderStatusCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const CaptureProviderStatusCommandResult.persistenceFailure()
    : this._(1, const {'accepted': false, 'error': 'persistence_failed'});

  final int exitCode;
  final Map<String, Object?> payload;
}

DateTime _utcNow() => DateTime.now().toUtc();

final class _Options {
  const _Options(this.databasePath);

  final String databasePath;

  factory _Options.parse(List<String> arguments) {
    String? databasePath;
    var jsonRequested = false;

    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (argument == '--json') {
        if (jsonRequested) {
          throw const FormatException('The JSON flag may appear once.');
        }
        jsonRequested = true;
        continue;
      }
      if (argument == '--database') {
        if (databasePath != null || index + 1 >= arguments.length) {
          throw const FormatException('A single database path is allowed.');
        }
        databasePath = arguments[++index];
        continue;
      }
      throw const FormatException('Unknown capture argument.');
    }

    if (!jsonRequested) {
      throw const FormatException('The JSON output flag is required.');
    }
    if (databasePath == null || databasePath.isEmpty) {
      throw const FormatException('The database path is required.');
    }
    if (File(databasePath).absolute.path != databasePath) {
      throw const FormatException('The database path must be absolute.');
    }
    return _Options(databasePath);
  }
}
```

- [ ] **Step 5: Wire the dispatcher and the exports**

In `apps/connector/bin/quota_connector.dart`, add the import and a block before the `unsupported_command` fallback:

```dart
import 'package:quota_connector/src/capture_provider_status_command.dart';
```

```dart
  if (arguments.isNotEmpty && arguments.first == 'capture-provider-status') {
    final result = await CaptureProviderStatusCommand().run(
      arguments.skip(1).toList(),
    );
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }
```

In `apps/connector/lib/quota_connector.dart`, add:

```dart
export 'src/capture_provider_status_command.dart';
export 'src/provider_status_feed_client.dart';
export 'src/sqlite_provider_status_store.dart';
```

- [ ] **Step 6: Run the tests to verify they pass**

Run: `cd apps/connector && dart format bin lib test && dart analyze && dart test -j 1 test/capture_provider_status_command_test.dart test/capture_provider_status_cli_test.dart`
Expected: 6 tests pass.

- [ ] **Step 7: Commit**

```sh
git add apps/connector/lib/src/capture_provider_status_command.dart apps/connector/bin/quota_connector.dart apps/connector/lib/quota_connector.dart apps/connector/test/capture_provider_status_command_test.dart apps/connector/test/capture_provider_status_cli_test.dart
git commit -F <scratchpad>/commit-task3.txt
```

Message: `feat(connector): add capture-provider-status`

---

### Task 4: Export `service` under schema version 2

**Files:**

- Modify: `apps/connector/lib/src/sqlite_client_state_reader.dart` (default `schemaVersion` to 2; add `_service`; attach it in `_claudeProvider` and `_codexProvider`)
- Test: `apps/connector/test/export_state_command_test.dart` (add tests)
- Test: `apps/connector/test/inspect_latest_cli_test.dart` (add one test)

**Interfaces:**

- Consumes: the tables from Task 2 by name.
- Produces: each provider map gains `'service': Map<String, Object?>?` with keys `observedAt` (ISO string), `poll` (`{'status', 'error'}`), `components` (list of `{'name', 'status'}`). `service` is null when the attempts table is absent or holds no row for that provider.

Read `export_state_command_test.dart` fully before editing: it has `_createClaudeSchema`, `_createCodexSchema`, `_climb`, `_insertCodexWindow`, `_exportedWindow`, `_hoursFromNow`, `_minutesFromNow` helpers and an `_export` or equivalent that runs `ExportStateCommand` and decodes the file. Reuse them; add a `_createStatusSchema` helper that executes the two `CREATE TABLE` statements from Task 2 verbatim, and an `_exportedProvider(databasePath, outputPath, provider)` helper that returns the provider map if the file does not already offer one.

- [ ] **Step 1: Write the failing export tests**

```dart
  test('carries the latest poll as service', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    _insertCodexWindow(
      database,
      observedAt: _minutesFromNow(-5),
      usedPercent: 20,
      resetsAt: _hoursFromNow(2),
    );
    _createStatusSchema(database);
    final older = _minutesFromNow(-10).millisecondsSinceEpoch;
    final latest = _minutesFromNow(-3).millisecondsSinceEpoch;
    database.execute('''
      INSERT INTO provider_status_poll_attempts
        (provider, observed_at_ms, status, error_category)
      VALUES ('codex', $older, 'failed', 'status_feed_unreachable'),
             ('codex', $latest, 'complete', NULL)
    ''');
    database.execute('''
      INSERT INTO provider_status_component_snapshots
        (provider, observed_at_ms, component_name, component_status)
      VALUES ('codex', $latest, 'Codex API', 'degraded_performance'),
             ('codex', $latest, 'CLI', 'brownout')
    ''');
    database.close();

    final document = _export(databasePath, outputPath);
    final provider = _exportedProvider(document, 'codex');

    expect(document['schemaVersion'], 2);
    expect(provider['service'], {
      'observedAt': DateTime.fromMillisecondsSinceEpoch(latest, isUtc: true)
          .toIso8601String(),
      'poll': {'status': 'complete', 'error': null},
      'components': [
        {'name': 'CLI', 'status': 'brownout'},
        {'name': 'Codex API', 'status': 'degraded_performance'},
      ],
    });
  });

  test('carries a failed poll with no components', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    _createStatusSchema(database);
    final at = _minutesFromNow(-3).millisecondsSinceEpoch;
    database.execute('''
      INSERT INTO provider_status_poll_attempts
        (provider, observed_at_ms, status, error_category)
      VALUES ('claude', $at, 'failed', 'status_feed_malformed')
    ''');
    database.close();

    final provider = _exportedProvider(_export(databasePath, outputPath), 'claude');

    expect((provider['service']! as Map)['poll'], {
      'status': 'failed',
      'error': 'status_feed_malformed',
    });
    expect((provider['service']! as Map)['components'], isEmpty);
  });

  test('exports service as null without the status tables', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    database.close();

    final document = _export(databasePath, outputPath);

    expect(document['schemaVersion'], 2);
    expect(_exportedProvider(document, 'claude')['service'], isNull);
  });

  test('exports service as null for a provider with no poll rows', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    _createStatusSchema(database);
    database.close();

    expect(_exportedProvider(_export(databasePath, outputPath), 'claude')['service'], isNull);
  });

  test('refuses an inconsistent stored poll', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    // The CHECK constraint is deliberately left out so the reader's own guard
    // is what is under test.
    database.execute('''
      CREATE TABLE provider_status_poll_attempts (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        status TEXT NOT NULL,
        error_category TEXT,
        PRIMARY KEY (provider, observed_at_ms)
      )
    ''');
    database.execute('''
      INSERT INTO provider_status_poll_attempts VALUES ('claude', 1, 'complete', 'x')
    ''');
    database.close();

    final result = const ExportStateCommand().run([
      '--json', '--database', databasePath, '--output', outputPath,
    ]);

    expect(result.exitCode, 1);
    expect(File(outputPath).existsSync(), isFalse);
  });
```

Add the helpers at the bottom of the file:

```dart
void _createStatusSchema(Database database) {
  database.execute('''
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
    )
  ''');
  database.execute('''
    CREATE TABLE IF NOT EXISTS provider_status_component_snapshots (
      provider TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      component_name TEXT NOT NULL,
      component_status TEXT NOT NULL,
      PRIMARY KEY (provider, observed_at_ms, component_name)
    )
  ''');
}

Map<String, Object?> _exportedProvider(
  Map<String, Object?> document,
  String provider,
) {
  final providers = document['providers']! as List;
  return providers.cast<Map>().firstWhere(
    (entry) => entry['provider'] == provider,
  ).cast<String, Object?>();
}
```

If the file has no `_export(databasePath, outputPath)` returning the decoded document, add one that runs `const ExportStateCommand().run(['--json', '--database', databasePath, '--output', outputPath])`, asserts exit code 0, and returns `jsonDecode(File(outputPath).readAsStringSync()) as Map<String, Object?>`.

Also update every existing assertion on `schemaVersion` in this file from 1 to 2 (grep `schemaVersion`).

- [ ] **Step 2: Write the failing inspect-latest test**

Append to `inspect_latest_cli_test.dart`, matching how the existing test launches the binary and creates the database file:

```dart
  test('runs against a database holding the status tables alone', () async {
    final databasePath = _defaultDatabasePath(temporaryDirectory.path);
    await File(databasePath).parent.create(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('''
      CREATE TABLE provider_status_poll_attempts (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        status TEXT NOT NULL,
        error_category TEXT,
        PRIMARY KEY (provider, observed_at_ms)
      )
    ''');
    database.execute('''
      INSERT INTO provider_status_poll_attempts VALUES ('codex', 1, 'complete', NULL)
    ''');
    database.close();

    final result = await _runInspectLatest(temporaryDirectory.path, databasePath);

    expect(result.exitCode, 0);
    expect(jsonDecode(result.stdout as String), {'claude': null, 'codex': null});
  });
```

Use the file's own launcher helper in place of `_runInspectLatest` if it has one under another name; if it launches inline, copy that launch verbatim.

- [ ] **Step 3: Run the tests to verify they fail**

Run: `cd apps/connector && dart test -j 1 test/export_state_command_test.dart test/inspect_latest_cli_test.dart`
Expected: the four `service` tests and the two `schemaVersion` expectations fail; the inconsistent-poll test fails with exit 0; the inspect-latest test passes already (no reader change is needed for it, and that is the point of the test).

- [ ] **Step 4: Change the reader**

In `sqlite_client_state_reader.dart`:

Change the constructor default: `const SqliteClientStateReader({this.schemaVersion = 2});`

Add `'service': _service(database, 'claude'),` to the map returned by `_claudeProvider`, after `'capture': null,`, and `'service': _service(database, 'codex'),` to the map returned by `_codexProvider`, after the `capture` entry.

Add the function near `_latestCapture`:

```dart
// ------------------------------------------------------------------ service

/// The latest status poll for a provider, or null when none was recorded.
///
/// Its observation time is independent of the provider's own, because the two
/// jobs run on separate schedules and a client must be able to say the status
/// is stale while the numbers are current.
Map<String, Object?>? _service(Database database, String provider) {
  if (!tableExists(database, 'provider_status_poll_attempts')) {
    return null;
  }
  final attempts = database.select(
    '''
    SELECT observed_at_ms, status, error_category
    FROM provider_status_poll_attempts
    WHERE provider = ?
    ORDER BY observed_at_ms DESC
    LIMIT 1
  ''',
    [provider],
  );
  if (attempts.isEmpty) {
    return null;
  }
  final attempt = attempts.single;
  final status = attempt['status'] as String;
  final error = attempt['error_category'] as String?;
  if ((status == 'complete') != (error == null)) {
    throw const FormatException('Stored poll status is inconsistent.');
  }
  final observedAtMs = attempt['observed_at_ms'] as int;
  final components =
      tableExists(database, 'provider_status_component_snapshots')
      ? database.select(
          '''
          SELECT component_name, component_status
          FROM provider_status_component_snapshots
          WHERE provider = ? AND observed_at_ms = ?
          ORDER BY component_name
        ''',
          [provider, observedAtMs],
        )
      : const <Row>[];
  return {
    'observedAt': _iso(observedAtMs),
    'poll': {'status': status, 'error': error},
    'components': [
      for (final row in components)
        {'name': row['component_name'], 'status': row['component_status']},
    ],
  };
}
```

`ExportStateCommand.run` already maps `FormatException` to `exportFailure`, so the inconsistent-poll test needs no command change.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `cd apps/connector && dart format lib test && dart analyze && dart test -j 1`
Expected: the whole connector suite passes, including the new tests.

- [ ] **Step 6: Commit**

```sh
git add apps/connector/lib/src/sqlite_client_state_reader.dart apps/connector/test/export_state_command_test.dart apps/connector/test/inspect_latest_cli_test.dart
git commit -F <scratchpad>/commit-task4.txt
```

Message: `feat(connector): export the latest status poll as service under schema 2`

This commit alone breaks the installed app, which refuses version 2. Task 5 lands before anything is deployed; do not build or install a bundle between them.

---

### Task 5: App parser

**Files:**

- Modify: `apps/mobile/lib/src/quota_state.dart`
- Test: `apps/mobile/test/quota_state_test.dart`

**Interfaces:**

- Produces: `const supportedSchemaVersion = 2`; `final class QuotaComponent { String name; String status; bool get isOperational; }`; `final class QuotaService { DateTime observedAt; QuotaCapture poll; List<QuotaComponent> components; bool isStaleAt(DateTime now); }`; `QuotaProvider.service` of type `QuotaService?`.

- [ ] **Step 1: Update the fixture and write the failing tests**

In `quota_state_test.dart`, change `_document()` to `'schemaVersion': 2` and add `'service': null,` to both provider entries after `'capture'`. Change the existing test `refuses a schema version it does not know` to set `schemaVersion` to 3, and change `expect(state.schemaVersion, 1)` to 2. Add:

```dart
  test('refuses the previous schema version', () {
    final document = _document()..['schemaVersion'] = 1;

    expect(
      () => QuotaState.parse(_encode(document)),
      throwsA(
        isA<UnsupportedQuotaSchema>()
            .having((error) => error.documentVersion, 'documentVersion', 1)
            .having((error) => error.supportedVersion, 'supportedVersion', 2),
      ),
    );
  });

  test('parses service with its poll and components', () {
    final document = _document();
    (document['providers']! as List)[1]['service'] = {
      'observedAt': '2026-09-03T05:15:00.000Z',
      'poll': {'status': 'complete', 'error': null},
      'components': [
        {'name': 'Codex API', 'status': 'degraded_performance'},
        {'name': 'CLI', 'status': 'operational'},
      ],
    };

    final state = QuotaState.parse(_encode(document));
    final service = state.providers[1].service!;

    expect(service.observedAt, DateTime.parse('2026-09-03T05:15:00.000Z'));
    expect(service.poll.isHealthy, isTrue);
    expect(service.components.map((c) => c.name), ['Codex API', 'CLI']);
    expect(service.components.first.isOperational, isFalse);
    expect(service.components.last.isOperational, isTrue);
    expect(service.isStaleAt(DateTime.parse('2026-09-03T05:22:00.000Z')), isFalse);
    expect(service.isStaleAt(DateTime.parse('2026-09-03T05:26:00.000Z')), isTrue);
  });

  test('parses a null service', () {
    final state = QuotaState.parse(_encode(_document()));

    expect(state.providers.first.service, isNull);
  });

  test('rejects a service whose components lack a status', () {
    final document = _document();
    (document['providers']! as List)[1]['service'] = {
      'observedAt': '2026-09-03T05:15:00.000Z',
      'poll': {'status': 'complete', 'error': null},
      'components': [
        {'name': 'Codex API'},
      ],
    };

    expect(() => QuotaState.parse(_encode(document)), throwsFormatException);
  });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd apps/mobile && flutter test test/quota_state_test.dart`
Expected: compile failure on `service`.

- [ ] **Step 3: Change the parser**

In `quota_state.dart`:

Change `const supportedSchemaVersion = 1;` to `const supportedSchemaVersion = 2;`.

Add `service` to `QuotaProvider`:

```dart
  const QuotaProvider({
    required this.provider,
    required this.observedAt,
    required this.capture,
    required this.service,
    required this.windows,
  });

  /// The provider's own published status, null when no poll was recorded.
  ///
  /// Read from the provider's public status page on the Mac and attached here
  /// so a failing capture can be attributed to the provider or to the Mac.
  final QuotaService? service;
```

and in `QuotaProvider._parse`:

```dart
    final service = entry['service'];
    return QuotaProvider(
      provider: _requiredString(entry, 'provider'),
      observedAt: _requiredTimestamp(entry, 'observedAt'),
      capture: capture == null ? null : QuotaCapture._parse(capture),
      service: service == null ? null : QuotaService._parse(service),
      windows: ...
```

Add after `QuotaCapture`:

```dart
/// What the provider's status page said about the components this connector
/// depends on, at the time of the latest poll.
final class QuotaService {
  const QuotaService({
    required this.observedAt,
    required this.poll,
    required this.components,
  });

  final DateTime observedAt;

  /// Whether the poll itself worked; the same shape as [QuotaCapture].
  final QuotaCapture poll;

  final List<QuotaComponent> components;

  /// The status poll runs on its own schedule, so it goes stale on its own.
  bool isStaleAt(DateTime now) =>
      now.difference(observedAt) > stalenessThreshold;

  Iterable<QuotaComponent> get troubled =>
      components.where((component) => !component.isOperational);

  static QuotaService _parse(Object? value) {
    final entry = _asMap(value, 'service');
    return QuotaService(
      observedAt: _requiredTimestamp(entry, 'observedAt'),
      poll: QuotaCapture._parse(entry['poll']),
      components: _requiredList(
        entry,
        'components',
      ).map(QuotaComponent._parse).toList(growable: false),
    );
  }
}

final class QuotaComponent {
  const QuotaComponent({required this.name, required this.status});

  final String name;

  /// The provider's own word for it, shown as sent.
  final String status;

  bool get isOperational => status == 'operational';

  static QuotaComponent _parse(Object? value) {
    final entry = _asMap(value, 'component');
    return QuotaComponent(
      name: _requiredString(entry, 'name'),
      status: _requiredString(entry, 'status'),
    );
  }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd apps/mobile && dart format lib test && flutter analyze && flutter test`
Expected: `quota_state_test.dart` passes; `quota_screen_test.dart` and `widget_test.dart` fail on the version gate because their fixtures still say 1. That is Task 6's first step.

- [ ] **Step 5: Commit**

```sh
git add apps/mobile/lib/src/quota_state.dart apps/mobile/test/quota_state_test.dart
git commit -F <scratchpad>/commit-task5.txt
```

Message: `feat(mobile): parse service under schema version 2`

---

### Task 6: App service line

**Files:**

- Modify: `apps/mobile/lib/src/quota_screen.dart`
- Test: `apps/mobile/test/quota_screen_test.dart`, `apps/mobile/test/widget_test.dart`

**Interfaces:**

- Consumes: `QuotaService`, `QuotaComponent`, `QuotaProvider.service` from Task 5.

- [ ] **Step 1: Fix the fixtures and write the failing tests**

In `quota_screen_test.dart` and `widget_test.dart`, set `'schemaVersion': 2` and add `'service': null,` after `'capture'` in every provider entry of every document fixture (grep `'capture'` to find them all). Then add to `quota_screen_test.dart`:

```dart
  testWidgets('names the degraded components', (tester) async {
    final document = _document();
    _codex(document)['capture'] = {
      'status': 'failed',
      'error': 'app_server_rate_limits_read_failed',
    };
    _codex(document)['service'] = _service(components: [
      {'name': 'Codex API', 'status': 'degraded_performance'},
      {'name': 'CLI', 'status': 'operational'},
    ]);

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Codex API: degraded performance'), findsOneWidget);
    expect(find.textContaining('CLI'), findsNothing);
    expect(find.textContaining('failure is on this Mac'), findsNothing);
  });

  testWidgets('points at the Mac when the provider reports no problem', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['capture'] = {
      'status': 'failed',
      'error': 'app_server_rate_limits_read_failed',
    };
    _codex(document)['service'] = _service(components: [
      {'name': 'Codex API', 'status': 'operational'},
      {'name': 'CLI', 'status': 'operational'},
    ]);

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('failure is on this Mac'), findsOneWidget);
    expect(find.textContaining('Capture failing'), findsOneWidget);
  });

  testWidgets('says nothing when capture and provider are both fine', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(components: [
      {'name': 'Codex API', 'status': 'operational'},
      {'name': 'CLI', 'status': 'operational'},
    ]);

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('provider reports'), findsNothing);
    expect(find.textContaining('Provider status'), findsNothing);
  });

  testWidgets('reports a failed status poll with its category', (tester) async {
    final document = _document();
    _codex(document)['service'] = _service(
      poll: {'status': 'failed', 'error': 'status_feed_unreachable'},
      components: [],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('could not be read'), findsOneWidget);
    expect(find.textContaining('status_feed_unreachable'), findsOneWidget);
  });

  testWidgets('reports a stale status poll before anything else', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(
      observedAt: '2026-09-03T04:00:00.000Z',
      components: [
        {'name': 'Codex API', 'status': 'major_outage'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Provider status is'), findsOneWidget);
    expect(find.textContaining('1h 22m old'), findsOneWidget);
    expect(find.textContaining('major outage'), findsNothing);
  });

  testWidgets('shows an unlisted status as the provider wrote it', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(components: [
      {'name': 'Codex API', 'status': 'brownout'},
    ]);

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Codex API: brownout'), findsOneWidget);
  });

  testWidgets('renders a degraded poll by its components, without a line of its own', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(
      poll: {'status': 'degraded', 'error': 'watched_component_missing'},
      components: [
        {'name': 'Codex API', 'status': 'major_outage'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Codex API: major outage'), findsOneWidget);
    expect(find.textContaining('watched_component_missing'), findsNothing);
  });

  testWidgets('renders a Claude service line without a capture', (
    tester,
  ) async {
    final document = _document();
    _claude(document)['service'] = _service(components: [
      {'name': 'Claude Code', 'status': 'partial_outage'},
    ]);

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Claude Code: partial outage'), findsOneWidget);
  });
```

Add the helpers at the bottom of the file:

```dart
Map<String, Object?> _claude(Map<String, Object?> document) =>
    (document['providers']! as List)[0] as Map<String, Object?>;

Map<String, Object?> _codex(Map<String, Object?> document) =>
    (document['providers']! as List)[1] as Map<String, Object?>;

/// A service entry observed two minutes before the default clock.
Map<String, Object?> _service({
  String observedAt = '2026-09-03T05:20:00.000Z',
  Map<String, Object?> poll = const {'status': 'complete', 'error': null},
  required List<Map<String, Object?>> components,
}) {
  return {'observedAt': observedAt, 'poll': poll, 'components': components};
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd apps/mobile && flutter test`
Expected: `widget_test.dart` and the untouched screen tests pass again; the seven new tests fail on missing text.

- [ ] **Step 3: Render the line**

In `quota_screen.dart`, inside `_ProviderCard.build`, after the `Capture failing` block and before the windows loop, add:

```dart
            if (_serviceLine(provider, now) case final line?) ...[
              const SizedBox(height: 6),
              Text(
                line,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _serviceLineIsSevere(provider, now)
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
            ],
```

Add at file scope, after `_ProviderCard`:

```dart
/// The one line the provider's own status page contributes, or null.
///
/// The rules run in this order, and the first that matches wins. A stale poll
/// is reported before its contents because a degraded component seen an hour
/// ago says nothing about now. The last rule is attribution in the other
/// direction: a failing capture against an operational provider points at the
/// Mac rather than at the provider.
String? _serviceLine(QuotaProvider provider, DateTime now) {
  final service = provider.service;
  if (service == null) {
    return null;
  }
  if (service.isStaleAt(now)) {
    return 'Provider status is ${_describeDuration(now.difference(service.observedAt))} old';
  }
  if (service.poll.status == 'failed') {
    return 'Provider status could not be read: ${service.poll.error}';
  }
  final troubled = service.troubled.toList();
  if (troubled.isNotEmpty) {
    final named = troubled
        .map((component) => '${component.name}: ${_spaced(component.status)}')
        .join(', ');
    return 'The provider reports $named';
  }
  final capture = provider.capture;
  if (capture != null && !capture.isHealthy) {
    return 'The provider reports no problem, so the failure is on this Mac';
  }
  return null;
}

/// Everything but the reassurance is a problem worth the error colour.
bool _serviceLineIsSevere(QuotaProvider provider, DateTime now) {
  final service = provider.service;
  if (service == null) {
    return false;
  }
  return service.isStaleAt(now) ||
      service.poll.status == 'failed' ||
      service.troubled.isNotEmpty;
}

/// The provider's status word with its underscores replaced, and nothing else
/// mapped: an unlisted value is shown as sent for the same reason it is stored
/// as sent.
String _spaced(String status) => status.replaceAll('_', ' ');
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd apps/mobile && dart format lib test && flutter analyze && flutter test`
Expected: all tests pass, analyzer clean.

- [ ] **Step 5: Commit**

```sh
git add apps/mobile/lib/src/quota_screen.dart apps/mobile/test/quota_screen_test.dart apps/mobile/test/widget_test.dart
git commit -F <scratchpad>/commit-task6.txt
```

Message: `feat(mobile): attribute a failing capture with the provider's status`

---

### Task 7: README and dictionary

**Files:**

- Modify: `README.md` (the `## Current scope` paragraph at lines 14 to 21; a new `## Capture provider status` section after `## Export state for a client`; the `## Verify locally` block if a test file name needs listing)
- Modify: `.cspell/custom-dictionary.txt` only if cspell reports a word

- [ ] **Step 1: Rewrite the scope paragraph**

Replace the sentence `The milestone does not start a background daemon, call provider or relay APIs, or include mobile UI.` with:

```markdown
The milestone does not start a background daemon, call provider or relay APIs for quota, or include mobile UI beyond the state screen.
```

Replace `The installation secret and every session key stay in the database, so that summary is an aggregate rather than the stored rows, and the connector still makes no network call of its own.` with:

```markdown
The installation secret and every session key stay in the database, so that summary is an aggregate rather than the stored rows.

The connector makes exactly one kind of network request of its own: `capture-provider-status` fetches `https://status.openai.com/api/v2/components.json` and `https://status.claude.com/api/v2/components.json`, anonymously, every five minutes when scheduled.
The request carries no credential, no cookie, no identifier, and no header beyond what `dart:io` sends on every request; nothing about this installation reaches either host.
```

- [ ] **Step 2: Add the command section**

After the `## Export state for a client` section and before `## Measured behavior`:

````markdown
## Capture provider status

When a capture fails, the failure category alone says nothing about whose fault it is. This command records what the provider's own status page says about the components the captures depend on:

```sh
quota_connector capture-provider-status --json --database /absolute/path/to/quota.sqlite3
```

It polls both providers in one run, stores each poll as an attempt row plus one row per watched component, and exits 0 only when both polls completed.
A failure on one provider does not stop the other from being recorded, and nothing is retried inside a run; the next scheduled run is the retry.

The watched components are `Codex API` and `CLI` on OpenAI's page and `Claude Code` and `Claude API (api.anthropic.com)` on Claude's.
A watched name missing from the feed is recorded as a `degraded` poll under `watched_component_missing`, so a rename is visible rather than silent.

`export-state` attaches the latest poll to each provider as `service`, and the app renders one line from it: the degraded components by name, or, when the capture is failing and the provider reports nothing, that the failure is on this Mac.

Scheduling is a manual step, like the other three jobs. A fourth LaunchAgent at the same cadence:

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
````

- [ ] **Step 3: Update the export section**

In `## Export state for a client`, after the paragraph beginning `For Codex, \`capture\` repeats the last capture status`, add:

```markdown
`service` carries the latest provider status poll for each provider, with its own `observedAt`, the poll's own `status` and `error` in the shape of `capture`, and the watched components with the status word the provider published.
It is null for a provider whose database has never recorded a poll.
The document is `schemaVersion` 2 from this release, and the app refuses version 1.
```

- [ ] **Step 4: Spell-check and verify**

Run: `cspell --no-progress --no-gitignore README.md`
Expected: no issues. If cspell names a word, add it to `.cspell/custom-dictionary.txt` in sorted position and rerun.

- [ ] **Step 5: Commit**

```sh
git add README.md .cspell/custom-dictionary.txt
git commit -F <scratchpad>/commit-task7.txt
```

Message: `docs: document capture-provider-status and the network line it crosses`

---

### Task 8: Full gates and push

**Files:** none new.

- [ ] **Step 1: Run every CI gate locally**

```sh
cd packages/quota_core && dart analyze && dart test
cd apps/connector && dart analyze && dart test -j 1
node --test apps/connector/test/claude_statusline_passthrough_test.cjs
dart format --output=none --set-exit-if-changed packages/quota_core/lib packages/quota_core/test apps/connector/bin apps/connector/lib apps/connector/test
node --check apps/connector/bin/claude_statusline_passthrough.cjs
git ls-files -z | xargs -0 cspell --no-progress --no-gitignore
cd apps/mobile && flutter analyze && flutter test
```

Expected: every command exits 0.

- [ ] **Step 2: Push and watch CI**

`git fetch origin` first and confirm `main` has not moved; then `git push origin main` and watch both workflows (`CI` and `Mobile`) with `gh run watch` until green. Pushing is an external-impact step: confirm with the operator if the session did not already receive approval for it.

---

### Task 9: Deploy on this Mac and record the verification

Everything here writes outside the repository. Announce each step in one line before running it. `uptime` first; a load average well above the core count means wait.

**Files:**

- Create: `docs/notes/2026-09-04-provider-status-capture-verification.md`
- Create on this machine: `$HOME/Library/LaunchAgents/com.dongminyu.quota-connector.status.plist`

- [ ] **Step 1: Build the bundle**

```sh
dart build cli --target apps/connector/bin/quota_connector.dart --output <scratchpad>/bundle-build
ls <scratchpad>/bundle-build/bundle/bin/quota_connector <scratchpad>/bundle-build/bundle/lib/libsqlite3.dylib
```

- [ ] **Step 2: Run the new command once against a scratch database**

```sh
<scratchpad>/bundle-build/bundle/bin/quota_connector capture-provider-status --json --database <scratchpad>/probe.sqlite3
```

Expected: `{"accepted":true,"providers":{"codex":{"status":"complete","error":null},"claude":{"status":"complete","error":null}}}` and exit 0. Query the rows with `sqlite3 <scratchpad>/probe.sqlite3 'select * from provider_status_component_snapshots'` and keep the output for the note. If either poll is not `complete`, stop and diagnose before installing anything.

- [ ] **Step 3: Replace the installed bundle and re-register the three jobs**

Announce, then:

```sh
cp -R "$HOME/.local/share/quota_connector/cli" <scratchpad>/cli-backup-before-status
launchctl bootout "gui/$(id -u)/com.dongminyu.quota-connector.codex"
launchctl bootout "gui/$(id -u)/com.dongminyu.quota-connector.notify"
launchctl bootout "gui/$(id -u)/com.dongminyu.quota-connector.export"
rm -rf "$HOME/.local/share/quota_connector/cli/bundle"
cp -R <scratchpad>/bundle-build/bundle "$HOME/.local/share/quota_connector/cli/bundle"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.dongminyu.quota-connector.codex.plist"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.dongminyu.quota-connector.notify.plist"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.dongminyu.quota-connector.export.plist"
```

Then `launchctl print "gui/$(id -u)/com.dongminyu.quota-connector.export" | grep -E 'state|last exit'` for each of the three, and confirm none shows `OS_REASON_CODESIGNING`.

- [ ] **Step 4: Register the fourth job**

Write `$HOME/Library/LaunchAgents/com.dongminyu.quota-connector.status.plist` as a copy of the export plist with `Label` set to `com.dongminyu.quota-connector.status` and `ProgramArguments` set to the bundle binary, `capture-provider-status`, `--json`, `--database`, `/Users/dongminyu/.local/state/quota_connector/quota.sqlite3`. Keep `EnvironmentVariables`, `WorkingDirectory`, `RunAtLoad`, and `StartInterval` 300 as they are.

Announce, then `launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.dongminyu.quota-connector.status.plist"`.

Then, because `RunAtLoad` fires immediately:

```sh
sqlite3 "$HOME/.local/state/quota_connector/quota.sqlite3" "select provider, datetime(observed_at_ms/1000,'unixepoch'), status, error_category from provider_status_poll_attempts order by observed_at_ms desc limit 4"
```

Expected: one row per provider written by the job. Then wait for the next export run, or run `export-state` by hand against the real database and a scratch output path, and confirm `schemaVersion` is 2 and both providers carry `service`.

- [ ] **Step 5: Confirm the app**

`cd apps/mobile && flutter run -d <booted simulator>` with the real `quota-state.json` copied into the simulator app's documents directory the way `docs/notes/2026-09-03-mobile-state-screen-verification.md` did, and confirm the provider cards render without the version refusal. If no simulator is booted, `xcrun simctl list devices booted` first and note the state rather than booting one on top of other load.

- [ ] **Step 6: Write the verification note**

`docs/notes/2026-09-04-provider-status-capture-verification.md`, in the shape of `docs/notes/2026-09-03-client-state-export-verification.md`: what was run, the exact acknowledgement JSON, the rows from Step 4, the `launchctl print` lines proving the four jobs are loaded and none failed code signing, the exported `service` object, and what the app showed. Record the `uptime` reading before the build. Spell-check it.

- [ ] **Step 7: Commit and push**

```sh
git add docs/notes/2026-09-04-provider-status-capture-verification.md
git commit -F <scratchpad>/commit-task9.txt
```

Message: `docs: record the first scheduled provider status poll`

Push under the same confirmation as Task 8.
