import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/ingest_claude_statusline_command.dart';
import 'package:quota_connector/src/sqlite_account_quota_window_store.dart';
import 'package:quota_connector/src/sqlite_client_state_reader.dart';
import 'package:quota_connector/src/sqlite_quota_reset_reader.dart';
import 'package:quota_connector/src/sqlite_quota_snapshot_store.dart';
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
  test('ranks a Codex account by a complete capture without windows', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/test.sqlite';
    final now = DateTime.utc(2026, 12, 13);
    final store = SqliteAccountQuotaWindowStore.open(path);
    final a = store.identify('user', 'first');
    final b = store.identify('user', 'second');
    final c = store.identify('user', 'third');
    try {
      for (final (minute, key, hasWindow) in [
        (0, a, true),
        (5, b, true),
        (6, c, false),
        (10, a, false),
      ]) {
        final bucket = {
          'limitId': 'codex',
          if (hasWindow)
            'primary': {
              'usedPercent': 20,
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
    final entries = [
      ...state['providers'] as List,
      ...state['otherAccounts'] as List,
    ].cast<Map<String, Object?>>();
    expect(entries.map((entry) => entry['accountKey']), [a, c, b]);
    expect(entries.map((entry) => (entry['windows'] as List).length), [
      0,
      0,
      1,
    ]);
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
            'session_id': 'session-$org',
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

  test('keeps stale Claude sessions from updating the next login', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/test.sqlite';
    final now = DateTime.utc(2026, 12, 13);
    Future<void> ingest(
      int minute,
      String session,
      String? user,
      int used,
    ) async {
      final result = await const IngestClaudeStatuslineCommand().run(
        arguments: [
          '--database',
          path,
          '--observed-at',
          now.add(Duration(minutes: minute)).toIso8601String(),
        ],
        standardInput: jsonEncode({
          'session_id': session,
          if (user != null) 'account_uuid': user,
          if (user != null) 'organization_uuid': 'synthetic-org',
          'rate_limits': {
            'seven_day': {'used_percentage': used},
          },
        }),
      );
      expect(result.exitCode, 0);
    }

    await ingest(0, 'raw-old-session', 'synthetic-first', 70);
    // A new session can be throttled before its first snapshot is stored.
    await ingest(1, 'raw-skipped-session', 'synthetic-first', 71);
    await ingest(5, 'raw-old-session', 'synthetic-second', 99);
    await ingest(6, 'raw-new-session', 'synthetic-second', 40);
    await ingest(11, 'raw-skipped-session', 'synthetic-second', 98);
    await ingest(12, 'raw-old-session', 'synthetic-first', 65);
    await ingest(16, 'raw-anonymous-session', null, 20);
    await ingest(21, 'raw-anonymous-session', 'synthetic-second', 97);

    final db = sqlite3.open(path);
    addTearDown(db.close);
    final rows = db.select('''
      SELECT account_key, session_key, seven_day_used_percentage AS used
      FROM quota_snapshots ORDER BY observed_at_ms
    ''');
    expect(rows.map((row) => row['used']), [70, 40, 65, 20]);
    final keyA = rows[0]['account_key'];
    final keyB = rows[1]['account_key'];
    expect(keyA, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(keyB, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(keyA, isNot(keyB));
    expect(rows.map((row) => row['account_key']), [keyA, keyB, keyA, null]);
    for (final row in rows) {
      expect(row['session_key'], matches(RegExp(r'^[a-f0-9]{64}$')));
    }
    final bytes = latin1.decode(File(path).readAsBytesSync());
    for (final raw in [
      'raw-old-session',
      'raw-skipped-session',
      'raw-new-session',
      'raw-anonymous-session',
      'synthetic-first',
      'synthetic-second',
      'synthetic-org',
    ]) {
      expect(bytes, isNot(contains(raw)));
    }
  });

  test('binds a session without storing an event that has no quota', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/test.sqlite';
    final now = DateTime.utc(2026, 12, 13);
    Future<bool> stored(
      int minute,
      String session,
      String user,
      int? used,
    ) async {
      final result = await const IngestClaudeStatuslineCommand().run(
        arguments: [
          '--database',
          path,
          '--observed-at',
          now.add(Duration(minutes: minute)).toIso8601String(),
        ],
        standardInput: jsonEncode({
          'session_id': session,
          'account_uuid': user,
          'organization_uuid': 'org',
          if (used != null)
            'rate_limits': {
              'seven_day': {'used_percentage': used},
            },
        }),
      );
      expect(result.exitCode, 0);
      return result.payload['skipped'] != true;
    }

    expect(await stored(0, 'no-quota-session', 'first', null), isFalse);
    // The event without quota must not consume the capture interval.
    expect(await stored(1, 'quota-session', 'first', 40), isTrue);
    // The event without quota still binds its session to the first login.
    expect(await stored(10, 'no-quota-session', 'second', 90), isFalse);

    final db = sqlite3.open(path);
    addTearDown(db.close);
    expect(
      db
          .select(
            'SELECT seven_day_used_percentage AS used FROM quota_snapshots',
          )
          .map((row) => row['used']),
      [40],
    );
  });

  test(
    'rejects quota that carries the weekly reset of another login',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/test.sqlite';
      final now = DateTime.utc(2026, 12, 13);
      final resets = {
        'first': now.add(const Duration(days: 3)),
        'second': now.add(const Duration(days: 4)),
      };
      Future<bool> stored(
        int minute,
        String session, {
        required String login,
        required String quotaOf,
        required int used,
      }) async {
        final result = await const IngestClaudeStatuslineCommand().run(
          arguments: [
            '--database',
            path,
            '--observed-at',
            now.add(Duration(minutes: minute)).toIso8601String(),
          ],
          standardInput: jsonEncode({
            'session_id': session,
            'account_uuid': login,
            'organization_uuid': 'org',
            'rate_limits': {
              'seven_day': {
                'used_percentage': used,
                'resets_at': resets[quotaOf]!.millisecondsSinceEpoch ~/ 1000,
              },
            },
          }),
        );
        expect(result.exitCode, 0);
        return result.payload['skipped'] != true;
      }

      // The login metadata can be wrong before either reset is known.
      expect(
        await stored(0, 's0', login: 'first', quotaOf: 'second', used: 50),
        isTrue,
      );
      // That row must not block the real readings of either account.
      expect(
        await stored(5, 's1', login: 'second', quotaOf: 'second', used: 51),
        isTrue,
      );
      expect(
        await stored(10, 's2', login: 'first', quotaOf: 'first', used: 90),
        isTrue,
      );
      expect(
        await stored(15, 's2', login: 'first', quotaOf: 'first', used: 91),
        isTrue,
      );

      for (final minute in [10, 15]) {
        expect(
          await stored(
            minute,
            's1',
            login: 'second',
            quotaOf: 'second',
            used: 51,
          ),
          isTrue,
        );
      }

      expect(
        await stored(20, 's3', login: 'first', quotaOf: 'second', used: 52),
        isFalse,
      );
      // The rejected event must not bind its session to the wrong login.
      expect(
        await stored(21, 's3', login: 'second', quotaOf: 'second', used: 53),
        isTrue,
      );
    },
  );

  group('weekly reset check', () {
    late String path;
    final now = DateTime.utc(2026, 12, 13);

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      path = '${dir.path}/test.sqlite';
    });

    Future<bool> stored(
      int minute,
      String session,
      String login,
      DateTime reset,
    ) async {
      final result = await const IngestClaudeStatuslineCommand().run(
        arguments: [
          '--database',
          path,
          '--observed-at',
          now.add(Duration(minutes: minute)).toIso8601String(),
        ],
        standardInput: jsonEncode({
          'session_id': session,
          'account_uuid': login,
          'organization_uuid': 'org',
          'rate_limits': {
            'seven_day': {
              'used_percentage': 50,
              'resets_at': reset.millisecondsSinceEpoch ~/ 1000,
            },
          },
        }),
      );
      expect(result.exitCode, 0);
      return result.payload['skipped'] != true;
    }

    test('holds after the weekly reset of the account passed', () async {
      final firstReset = now.add(const Duration(hours: 1));
      final secondReset = now.add(const Duration(hours: 8));
      for (final minute in [0, 5, 10]) {
        expect(await stored(minute, 's1', 'first', firstReset), isTrue);
        expect(await stored(minute, 's2', 'second', secondReset), isTrue);
      }

      // The first account has no unexpired reset at this point.
      expect(await stored(90, 's3', 'first', secondReset), isFalse);
      const week = Duration(days: 7);
      expect(await stored(95, 's1', 'first', firstReset.add(week)), isTrue);
      // Both accounts moved to their next weekly window.
      expect(await stored(600, 's4', 'first', secondReset.add(week)), isFalse);
    });

    test('recovers when two accounts first stored the swapped reset', () async {
      final firstReset = now.add(const Duration(days: 3));
      final secondReset = now.add(const Duration(days: 4));
      expect(await stored(0, 'x1', 'first', secondReset), isTrue);
      expect(await stored(0, 'x2', 'second', firstReset), isTrue);

      for (final minute in [5, 10, 15]) {
        expect(await stored(minute, 's1', 'first', firstReset), isTrue);
        expect(await stored(minute, 's2', 'second', secondReset), isTrue);
      }
      expect(await stored(20, 's3', 'first', secondReset), isFalse);
      expect(await stored(20, 's4', 'second', firstReset), isFalse);
    });
  });

  test('uses legacy Claude history before assigning a session', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/test.sqlite';
    final now = DateTime.utc(2026, 12, 13);
    final store = SqliteQuotaSnapshotStore.open(path);
    try {
      for (final (session, users) in [
        ('known-session', <String?>['first']),
        ('ambiguous-session', <String?>['first', 'second']),
        ('anonymous-session', <String?>[null]),
      ]) {
        final snapshot = ClaudeStatuslineSnapshot.parse(
          {'session_id': session},
          observedAt: now,
          installationSecret: store.installationSecret,
        );
        for (final user in users) {
          store.save(
            snapshot,
            account: user == null
                ? null
                : accountKey(store.installationSecret, 'claude', user, 'org'),
          );
        }
      }
    } finally {
      store.close();
    }

    for (final (session, attemptedUser) in [
      ('known-session', 'second'),
      ('ambiguous-session', 'first'),
      ('anonymous-session', 'first'),
    ]) {
      final result = await const IngestClaudeStatuslineCommand().run(
        arguments: [
          '--database',
          path,
          '--observed-at',
          now.add(const Duration(minutes: 15)).toIso8601String(),
        ],
        standardInput: jsonEncode({
          'session_id': session,
          'account_uuid': attemptedUser,
          'organization_uuid': 'org',
          'rate_limits': {
            'seven_day': {'used_percentage': 45},
          },
        }),
      );
      expect(result.exitCode, 0);
      expect(result.payload['skipped'], isTrue);
    }
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    addTearDown(db.close);
    expect(db.select('SELECT id FROM quota_snapshots'), hasLength(4));
  });
}
