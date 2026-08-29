import 'dart:io';

import 'package:quota_connector/quota_connector.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'account-quota-store-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('round trips nullable account quota fields', () {
    final store = SqliteAccountQuotaWindowStore.open(databasePath);
    addTearDown(store.close);

    store.saveSnapshot(_completeSnapshot());

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT
        provider,
        observed_at_ms,
        source_version,
        bucket_key,
        limit_id,
        limit_name,
        window_slot,
        used_percent,
        window_duration_mins,
        resets_at_ms
      FROM account_quota_window_snapshots
      ORDER BY bucket_key, window_slot
    ''');

    expect(rows, hasLength(2));
    final fallback = rows.first;
    expect(fallback['provider'], 'codex');
    expect(fallback['observed_at_ms'], 1787788800000);
    expect(fallback['source_version'], '0.150.0');
    expect(fallback['bucket_key'], '@fallback');
    expect(fallback['limit_id'], isNull);
    expect(fallback['limit_name'], isNull);
    expect(fallback['window_slot'], 'primary');
    expect(fallback['used_percent'], 101.0);
    expect(fallback['window_duration_mins'], isNull);
    expect(fallback['resets_at_ms'], isNull);

    final codex = rows.last;
    expect(codex['bucket_key'], 'codex');
    expect(codex['limit_id'], 'codex');
    expect(codex['limit_name'], 'Codex');
    expect(codex['window_slot'], 'secondary');
    expect(codex['used_percent'], 34.0);
    expect(codex['window_duration_mins'], 10080);
    expect(codex['resets_at_ms'], 1788397200000);
  });

  test(
    'rolls back the capture status when an inserted quota row conflicts',
    () {
      final store = SqliteAccountQuotaWindowStore.open(databasePath);
      store.close();
      final seed = sqlite3.open(databasePath);
      seed.execute(
        '''
        INSERT INTO account_quota_window_snapshots (
          provider,
          observed_at_ms,
          source_version,
          bucket_key,
          limit_id,
          limit_name,
          window_slot,
          used_percent,
          window_duration_mins,
          resets_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
        [
          'codex',
          1787788800000,
          '0.150.0',
          '@fallback',
          null,
          null,
          'primary',
          101.0,
          null,
          null,
        ],
      );
      seed.close();

      final writer = SqliteAccountQuotaWindowStore.open(databasePath);
      addTearDown(writer.close);

      expect(
        () => writer.saveSnapshot(_completeSnapshot()),
        throwsA(isA<SqliteException>()),
      );

      final database = sqlite3.open(databasePath);
      addTearDown(database.close);
      final snapshotCount = database.select('''
      SELECT count(*) AS count
      FROM account_quota_window_snapshots
    ''').single['count'];
      expect(snapshotCount, 1);
      final attemptCount = database.select('''
      SELECT count(*) AS count
      FROM account_quota_capture_attempts
    ''').single['count'];
      expect(attemptCount, 0);
    },
  );
}

CodexRateLimitsSnapshot _completeSnapshot() {
  return CodexRateLimitsSnapshot.parse(
    {
      'rateLimits': {
        'limitId': null,
        'limitName': null,
        'primary': {
          'usedPercent': 101,
          'windowDurationMins': null,
          'resetsAt': null,
        },
        'secondary': null,
      },
      'rateLimitsByLimitId': {
        '@fallback': {
          'limitId': null,
          'limitName': null,
          'primary': {
            'usedPercent': 101,
            'windowDurationMins': null,
            'resetsAt': null,
          },
          'secondary': null,
        },
        'codex': {
          'limitId': 'codex',
          'limitName': 'Codex',
          'primary': null,
          'secondary': {
            'usedPercent': 34,
            'windowDurationMins': 10080,
            'resetsAt': 1788397200,
          },
        },
      },
    },
    observedAt: DateTime.parse('2026-08-27T00:00:00Z'),
    sourceVersion: '0.150.0',
  );
}
