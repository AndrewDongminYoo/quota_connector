import 'dart:io';

import 'package:quota_connector/src/sqlite_account_quota_window_store.dart';
import 'package:quota_connector/src/sqlite_client_state_reader.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('the latest export breaks tied captures by account consistently', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final db = '${dir.path}/state.db';
    final now = DateTime.utc(2026, 12, 13);
    final store = SqliteAccountQuotaWindowStore.open(db);
    try {
      store.saveFailure(
        observedAt: now,
        sourceVersion: null,
        errorCategory: 'codex_not_found',
      );
      for (final key in ['b', 'a']) {
        final bucket = {
          'limitId': 'codex',
          'primary': {
            'usedPercent': key == 'a' ? 20 : 30,
            'windowDurationMins': 10080,
            'resetsAt': 1800000000,
          },
        };
        store.saveSnapshot(
          CodexRateLimitsSnapshot.parse(
            {
              'rateLimits': bucket,
              'rateLimitsByLimitId': {'codex': bucket},
            },
            observedAt: now,
            sourceVersion: 'test',
          ),
          account: key,
        );
      }
    } finally {
      store.close();
    }
    final database = sqlite3.open(db);
    database.execute(
      'CREATE INDEX by_time ON account_quota_capture_attempts(provider, observed_at_ms DESC, account_key ASC, status, error_category)',
    );
    database.close();
    final state = const SqliteClientStateReader().read(db, now: now);
    final entry = (state['providers'] as List).single;
    expect(entry['accountKey'], 'b');
    expect(entry['capture']['status'], 'complete');
    expect(entry['windows'].single['usedPercent'], 30);
    expect((state['otherAccounts'] as List).single['accountKey'], 'a');
  });
}
