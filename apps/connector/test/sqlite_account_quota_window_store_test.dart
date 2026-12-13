import 'dart:io';

import 'package:quota_connector/quota_connector.dart';
import 'package:quota_connector/src/sqlite_latest_quota_reader.dart';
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

  test(
    'keeps simultaneous Codex accounts and the unassigned stream separate',
    () {
      final first = SqliteAccountQuotaWindowStore.open(databasePath);
      addTearDown(first.close);
      final second = SqliteAccountQuotaWindowStore.open(databasePath);
      addTearDown(second.close);
      final a = first.identify('user', 'workspace-a');
      final b = second.identify('user', 'workspace-b');
      first.saveSnapshot(_completeSnapshot(), account: a);
      second.saveSnapshot(_completeSnapshot(weeklyUsage: 55), account: b);
      first.saveSnapshot(_completeSnapshot(weeklyUsage: 77));

      for (final account in [a, b, null]) {
        expect(
          () => first.saveSnapshot(_completeSnapshot(), account: account),
          throwsA(isA<SqliteException>()),
        );
      }
      final db = sqlite3.open(databasePath, mode: OpenMode.readOnly);
      addTearDown(db.close);
      for (final (account, used) in [(a, 34), (b, 55), (null, 77)]) {
        final attempts = db.select(
          'SELECT status FROM account_quota_capture_attempts WHERE account_key IS ?',
          [account],
        );
        expect(attempts.single['status'], 'complete');
        final rows = db.select(
          '''
        SELECT used_percent FROM account_quota_window_snapshots
        WHERE account_key IS ? AND window_slot = 'secondary'
      ''',
          [account],
        );
        expect(rows.single['used_percent'], used);
      }
      final latest = const SqliteLatestQuotaReader().read(databasePath);
      final windows = (latest['codex'] as Map)['windows'] as List;
      expect(windows, hasLength(2));
      expect(windows.last['usedPercent'], a.compareTo(b) > 0 ? 34 : 55);
    },
  );

  for (final hasAccountColumn in [false, true]) {
    test(
      'migrates legacy attempts and windows with account column $hasAccountColumn',
      () {
        final seed = sqlite3.open(databasePath);
        final accountColumn = hasAccountColumn ? 'account_key TEXT,' : '';
        seed.execute('''
        CREATE TABLE account_quota_capture_attempts (
          provider TEXT NOT NULL,
          observed_at_ms INTEGER NOT NULL,
          source_version TEXT,
          status TEXT NOT NULL,
          error_category TEXT,
          $accountColumn
          PRIMARY KEY (provider, observed_at_ms)
        );
        CREATE TABLE account_quota_window_snapshots (
          provider TEXT NOT NULL,
          observed_at_ms INTEGER NOT NULL,
          source_version TEXT,
          bucket_key TEXT NOT NULL,
          limit_id TEXT,
          limit_name TEXT,
          window_slot TEXT NOT NULL,
          used_percent REAL NOT NULL,
          window_duration_mins INTEGER,
          resets_at_ms INTEGER,
          $accountColumn
          PRIMARY KEY (provider, observed_at_ms, bucket_key, window_slot)
        );
      ''');
        final legacyUsage = hasAccountColumn ? ", 'legacy-identified'" : '';
        seed.execute('''
        INSERT INTO account_quota_capture_attempts
          VALUES ('codex', 1787788800000, 'legacy', 'degraded', 'test_error'
            $legacyUsage);
        INSERT INTO account_quota_window_snapshots
          VALUES ('codex', 1787788800000, 'legacy', 'codex', 'codex', 'Legacy',
            'secondary', 88, 10080, 1788397200000 $legacyUsage);
      ''');
        seed.close();

        final migrated = SqliteAccountQuotaWindowStore.open(databasePath);
        final account = migrated.identify('user', 'workspace-a');
        migrated.saveSnapshot(_completeSnapshot(), account: account);
        migrated.close();

        SqliteAccountQuotaWindowStore.open(databasePath).close();
        final db = sqlite3.open(databasePath, mode: OpenMode.readOnly);
        addTearDown(db.close);
        final previous = hasAccountColumn ? 'legacy-identified' : null;
        final attempt = db
            .select(
              '''
        SELECT source_version, status, error_category FROM account_quota_capture_attempts
        WHERE account_key IS ?
      ''',
              [previous],
            )
            .single;
        expect(attempt['source_version'], 'legacy');
        expect(attempt['status'], 'degraded');
        expect(attempt['error_category'], 'test_error');
        final legacy = db
            .select(
              '''
        SELECT limit_name, used_percent, resets_at_ms
        FROM account_quota_window_snapshots WHERE account_key IS ?
      ''',
              [previous],
            )
            .single;
        expect(legacy['limit_name'], 'Legacy');
        expect(legacy['used_percent'], 88);
        expect(legacy['resets_at_ms'], 1788397200000);
        expect(
          db.select('PRAGMA integrity_check').single['integrity_check'],
          'ok',
        );
      },
    );
  }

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

CodexRateLimitsSnapshot _completeSnapshot({int weeklyUsage = 34}) {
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
            'usedPercent': weeklyUsage,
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
