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
    expect(
      components.last['observed_at_ms'],
      observedAt.millisecondsSinceEpoch,
    );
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
      () => database.execute('''
        INSERT INTO provider_status_poll_attempts
          (provider, observed_at_ms, status, error_category)
        VALUES ('codex', 1, 'failed', NULL)
      '''),
      throwsA(isA<SqliteException>()),
    );
  });

  test('opens twice against the same file without failing', () {
    SqliteProviderStatusStore.open(databasePath).close();
    SqliteProviderStatusStore.open(databasePath).close();
  });
}
