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

    store.saveAll([
      _snapshot(
        bucketKey: '@fallback',
        limitId: null,
        limitName: null,
        slot: QuotaWindowSlot.primary,
        usedPercent: 101.5,
        duration: null,
        resetsAt: null,
      ),
      _snapshot(
        bucketKey: 'codex',
        limitId: 'codex',
        limitName: 'Codex',
        slot: QuotaWindowSlot.secondary,
        usedPercent: 34,
        duration: 10080,
        resetsAt: DateTime.parse('2026-09-03T01:00:00Z'),
      ),
    ]);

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
    expect(fallback['used_percent'], 101.5);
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

  test('rolls back every row when one insert violates the primary key', () {
    final store = SqliteAccountQuotaWindowStore.open(databasePath);
    addTearDown(store.close);
    final snapshot = _snapshot(
      bucketKey: 'codex',
      limitId: 'codex',
      limitName: null,
      slot: QuotaWindowSlot.primary,
      usedPercent: 12,
      duration: 300,
      resetsAt: null,
    );

    expect(
      () => store.saveAll([snapshot, snapshot]),
      throwsA(isA<SqliteException>()),
    );

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final count = database.select('''
      SELECT count(*) AS count
      FROM account_quota_window_snapshots
    ''').single['count'];
    expect(count, 0);
  });

  test('rolls back a row with a non-positive window duration', () {
    final store = SqliteAccountQuotaWindowStore.open(databasePath);
    addTearDown(store.close);

    expect(
      () => store.saveAll([
        _snapshot(
          bucketKey: 'codex',
          limitId: 'codex',
          limitName: null,
          slot: QuotaWindowSlot.primary,
          usedPercent: 12,
          duration: 0,
          resetsAt: null,
        ),
      ]),
      throwsA(isA<SqliteException>()),
    );

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final count = database.select('''
      SELECT count(*) AS count
      FROM account_quota_window_snapshots
    ''').single['count'];
    expect(count, 0);
  });
}

AccountQuotaWindowSnapshot _snapshot({
  required String bucketKey,
  required String? limitId,
  required String? limitName,
  required QuotaWindowSlot slot,
  required double usedPercent,
  required int? duration,
  required DateTime? resetsAt,
}) {
  return AccountQuotaWindowSnapshot(
    provider: 'codex',
    bucketKey: bucketKey,
    limitId: limitId,
    limitName: limitName,
    windowSlot: slot,
    usedPercent: usedPercent,
    windowDurationMins: duration,
    resetsAt: resetsAt,
    observedAt: DateTime.parse('2026-08-27T00:00:00Z'),
    sourceVersion: '0.150.0',
  );
}
