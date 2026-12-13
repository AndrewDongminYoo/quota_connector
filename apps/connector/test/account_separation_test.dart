import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/ingest_claude_statusline_command.dart';
import 'package:quota_connector/src/sqlite_account_quota_window_store.dart';
import 'package:quota_connector/src/sqlite_client_state_reader.dart';
import 'package:quota_connector/src/sqlite_quota_reset_reader.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test(
    'an unidentified failure preserves the last identified Codex window',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/quota.sqlite';
      final now = DateTime.utc(2026, 12, 13);
      final store = SqliteAccountQuotaWindowStore.open(path);
      final key = store.identify('user', 'workspace');
      try {
        final bucket = {
          'limitId': 'codex',
          'secondary': {
            'usedPercent': 29,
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
        store.saveFailure(
          observedAt: now.add(const Duration(minutes: 5)),
          sourceVersion: null,
          errorCategory: 'codex_not_found',
        );
      } finally {
        store.close();
      }
      final state = const SqliteClientStateReader().read(
        path,
        now: now.add(const Duration(minutes: 6)),
      );
      final provider = (state['providers'] as List).single as Map;
      expect(provider['accountKey'], key);
      expect(provider['observedAt'], now.toIso8601String());
      expect(provider['capture']['status'], 'failed');
      expect((provider['windows'] as List).single['usedPercent'], 29);
      expect(state.containsKey('otherAccounts'), isFalse);
    },
  );

  test('Codex exports independent weekly windows and keeps legacy history unassigned', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/test.sqlite';
    final now = DateTime.utc(2026, 12, 13);
    final store = SqliteAccountQuotaWindowStore.open(path);
    final a = store.identify('same-user', 'first');
    final b = store.identify('same-user', 'second');
    try {
      for (final (minute, key, usage) in [
        (0, null, 100),
        (5, a, 90),
        (10, b, 20),
      ]) {
        final bucket = {
          'limitId': 'codex',
          'primary': {
            'usedPercent': usage,
            'windowDurationMins': 10080,
            'resetsAt': 1800000000 + minute * 3600,
          },
        };
        store.saveSnapshot(
          CodexRateLimitsSnapshot.parse(
            {
              'rateLimits': bucket,
              'rateLimitsByLimitId': {'codex': bucket},
            },
            observedAt: now.add(Duration(minutes: minute)),
            sourceVersion: 'test',
          ),
          account: key,
        );
      }
    } finally {
      store.close();
    }
    final state = const SqliteClientStateReader().read(
      path,
      now: now.add(const Duration(minutes: 11)),
    );
    expect(state['providers'], hasLength(1));
    final entries = [
      ...state['providers'] as List,
      ...state['otherAccounts'] as List,
    ].cast<Map<String, Object?>>();
    expect(
      {
        for (final e in entries)
          e['accountKey']: (e['windows'] as List).single['usedPercent'],
      },
      {null: 100, a: 90, b: 20},
    );
    expect(const SqliteQuotaResetReader().read(path)['codex'], isEmpty);
  });
  test(
    'switching organizations isolates sampling, resets and projections',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/test.sqlite';
      final now = DateTime.utc(2026, 12, 13);
      for (final (minute, org, usage) in [
        (0, 'first', 99),
        (1, 'second', 2),
        (2, 'first', 100),
      ]) {
        final result = await const IngestClaudeStatuslineCommand().run(
          arguments: [
            '--database',
            path,
            '--observed-at',
            now.add(Duration(minutes: minute)).toIso8601String(),
          ],
          standardInput: jsonEncode({
            'session_id': 'session',
            'account_uuid': 'fake-account',
            'organization_uuid': org,
            'rate_limits': {
              'seven_day': {
                'used_percentage': usage,
                'resets_at': 1800000000 + 3600 * minute,
              },
            },
          }),
        );
        expect(result.exitCode, 0);
      }
      final db = sqlite3.open(path);
      addTearDown(db.close);
      expect(db.select('SELECT * FROM quota_snapshots'), hasLength(2));
      final state = const SqliteClientStateReader().read(
        path,
        now: now.add(const Duration(minutes: 3)),
      );
      expect(state['providers'], hasLength(1));
      final entries = [
        ...state['providers'] as List,
        ...state['otherAccounts'] as List,
      ].cast<Map<String, Object?>>();
      expect(entries.map((p) => p['accountKey']).toSet(), hasLength(2));
      expect(jsonEncode(state), isNot(contains('fake-account')));
      for (final p in entries) {
        expect(p['accountKey'], matches(RegExp(r'^[a-f0-9]{64}$')));
        expect((p['windows'] as List).single['projection']['sampleCount'], 1);
      }
      expect(const SqliteQuotaResetReader().read(path)['claude'], isEmpty);
    },
  );
}
