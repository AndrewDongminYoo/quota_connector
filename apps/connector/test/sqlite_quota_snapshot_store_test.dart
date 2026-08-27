import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/quota_connector.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const rawSessionId = 'session-for-test-only';
const expectedSessionKey =
    'b996ba744b966819aeeea15b27f24c81e47a5a1ef7ef8db19fab81f7dacc17bd';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'quota-connector-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test(
    'persists normalized quota fields without the raw session identifier',
    () {
      final databasePath = '${temporaryDirectory.path}/quota.sqlite';
      final store = SqliteQuotaSnapshotStore.open(databasePath);
      addTearDown(store.close);

      store.save(_snapshot());

      final database = sqlite3.open(databasePath);
      addTearDown(database.close);
      final rows = database.select('''
      SELECT
        provider,
        session_key,
        observed_at_ms,
        five_hour_used_percentage,
        five_hour_resets_at_ms,
        seven_day_used_percentage,
        seven_day_resets_at_ms
      FROM quota_snapshots
    ''');

      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row['provider'], 'claude');
      expect(row['session_key'], expectedSessionKey);
      expect(row['session_key'], isNot(rawSessionId));
      expect(row['observed_at_ms'], 1787707425000);
      expect(row['five_hour_used_percentage'], 72.5);
      expect(row['five_hour_resets_at_ms'], 1787722800000);
      expect(row['seven_day_used_percentage'], 43.0);
      expect(row['seven_day_resets_at_ms'], 1788048000000);
    },
  );

  test('keeps one opaque installation secret for the selected database', () {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final firstStore = SqliteQuotaSnapshotStore.open(databasePath);
    final firstSecret = List<int>.from(firstStore.installationSecret);
    firstStore.close();

    final secondStore = SqliteQuotaSnapshotStore.open(databasePath);
    addTearDown(secondStore.close);

    expect(firstSecret, hasLength(32));
    expect(secondStore.installationSecret, firstSecret);
  });
}

ClaudeStatuslineSnapshot _snapshot() {
  return ClaudeStatuslineSnapshot.parse(
    {
      'session_id': rawSessionId,
      'rate_limits': {
        'five_hour': {
          'used_percentage': 72.5,
          'resets_at': '2026-08-26T05:40:00Z',
        },
        'seven_day': {
          'used_percentage': 43,
          'resets_at': '2026-08-30T00:00:00Z',
        },
      },
    },
    observedAt: DateTime.parse('2026-08-26T01:23:45Z'),
    installationSecret: utf8.encode('test-installation-secret'),
  );
}
