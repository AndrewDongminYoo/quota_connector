import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/notify_quota_reissues_command.dart';
import 'package:quota_connector/src/quota_notification_delivery.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'notify-quota-reissues-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test(
    'previews first-run suppression and eligible work without writing',
    () async {
      final database = sqlite3.open(databasePath);
      _createClaudeSchema(database);
      _insertClaudeReissue(database);
      database.close();
      final delivery = _RecordingDelivery();
      final beforeBaseline = File(databasePath).readAsBytesSync();

      for (var attempt = 0; attempt < 2; attempt++) {
        final preview = await _run(delivery, databasePath, dryRun: true);
        expect(preview.exitCode, 0);
        expect(preview.payload, {
          'accepted': true,
          'dryRun': true,
          'pendingTransitions': 0,
          'suppressedTransitions': 1,
        });
      }
      expect(File(databasePath).readAsBytesSync(), beforeBaseline);
      expect(delivery.messages, isEmpty);
      final baseline = await _run(delivery, databasePath);
      expect(baseline.payload['backfilled'], true);

      final reopened = sqlite3.open(databasePath);
      _insertClaudeReissue(
        reopened,
        beforeObservedAt: '2026-08-31T10:35:00Z',
        afterObservedAt: '2026-08-31T10:40:00Z',
        beforeResetsAt: '2026-08-31T10:45:00Z',
        afterResetsAt: '2026-08-31T15:45:00Z',
      );
      reopened.close();
      final beforeDelivery = File(databasePath).readAsBytesSync();
      for (var attempt = 0; attempt < 2; attempt++) {
        final preview = await _run(delivery, databasePath, dryRun: true);
        expect(preview.exitCode, 0);
        expect(preview.payload['pendingTransitions'], 1);
        expect(preview.payload['suppressedTransitions'], 0);
        expect(jsonEncode(preview.payload), isNot(contains(databasePath)));
        expect(jsonEncode(preview.payload), isNot(contains(_sessionKey)));
      }
      expect(File(databasePath).readAsBytesSync(), beforeDelivery);
      expect(delivery.messages, isEmpty);

      final live = await _run(delivery, databasePath);
      expect(live.payload['delivered'], 1);
      final afterClaim = await _run(delivery, databasePath, dryRun: true);
      expect(afterClaim.payload['pendingTransitions'], 0);
      final repeat = await _run(delivery, databasePath);
      expect(repeat.payload['delivered'], 0);
      expect(delivery.messages, hasLength(1));
    },
  );

  test('rejects duplicate dry-run flags', () async {
    final result = await NotifyQuotaReissuesCommand(
      delivery: _RecordingDelivery(),
    ).run(['--json', '--database', databasePath, '--dry-run', '--dry-run']);

    expect(result.exitCode, 64);
    expect(result.payload['error'], 'invalid_input');
    expect(File(databasePath).existsSync(), false);
  });

  test(
    'leaves a re-issue pending while native notifications are unavailable',
    () async {
      final database = sqlite3.open(databasePath);
      _createClaudeSchema(database);
      _insertClaudeReissue(database);
      final delivery = _RecordingDelivery()..available = false;

      final baseline = await _run(delivery, databasePath);
      expect(baseline.payload['backfilled'], true);
      expect(delivery.availabilityChecks, 0);
      _insertClaudeReissue(
        database,
        beforeObservedAt: '2026-08-31T10:35:00Z',
        afterObservedAt: '2026-08-31T10:40:00Z',
        beforeResetsAt: '2026-08-31T10:45:00Z',
        afterResetsAt: '2026-08-31T15:45:00Z',
      );
      database.close();

      final unavailable = await _run(delivery, databasePath);
      expect(unavailable.payload, {
        'accepted': false,
        'error': 'notification_unavailable',
      });
      expect(delivery.messages, isEmpty);
      expect(delivery.availabilityChecks, 1);
      final preview = await _run(delivery, databasePath, dryRun: true);
      expect(preview.payload['pendingTransitions'], 1);
      expect(delivery.availabilityChecks, 1);

      delivery.available = true;
      final sent = await _run(delivery, databasePath);
      expect(sent.payload['delivered'], 1);
      final repeat = await _run(delivery, databasePath);
      expect(repeat.payload['recorded'], 0);
      expect(delivery.availabilityChecks, 2);
      expect(delivery.messages, hasLength(1));
    },
  );

  test(
    'detects fresh Antigravity exhaustion and recovery per window',
    () async {
      final database = _openAntigravityFixture(databasePath);
      _insertGemini(database, 0, fiveHour: 80, weekly: 100, reset: 0);
      _insertGemini(database, 1, fiveHour: 100, weekly: 100, reset: 1);
      final delivery = _RecordingDelivery();
      final baseline = await _run(delivery, databasePath, now: _geminiTime(1));
      expect(baseline.payload['backfilled'], true);
      expect(baseline.payload['recorded'], 1);
      expect(delivery.messages, isEmpty);

      _insertGemini(database, 2, fiveHour: 100, weekly: 90, reset: 1);
      final recover = await _run(delivery, databasePath, now: _geminiTime(2));
      expect(recover.payload['delivered'], 1);
      expect(delivery.messages.single.title, 'Antigravity quota recovered');
      expect(delivery.messages.single.body, contains('Gemini weekly'));

      _insertGemini(database, 3, fiveHour: 95, weekly: 100, reset: 1);
      final failedDelivery = _RecordingDelivery(failFirst: true);
      final failure = await _run(
        failedDelivery,
        databasePath,
        now: _geminiTime(3),
      );
      expect(failure.payload['recorded'], 2);
      expect(failure.payload['failed'], 1);
      expect(failure.payload['delivered'], 1);
      expect(failedDelivery.messages, hasLength(2));
      expect(failedDelivery.messages.first.body, contains('Gemini five-hour'));
      expect(failedDelivery.messages.last.title, 'Antigravity quota exhausted');

      final repeat = await _run(delivery, databasePath, now: _geminiTime(3));
      expect(repeat.payload['recorded'], 0);
      expect(delivery.messages, hasLength(1));
      database.close();
    },
  );

  test(
    'does not cross missing buckets, failed captures or stale gaps',
    () async {
      final database = _openAntigravityFixture(databasePath);
      _createCodexSchema(database);
      _insertCodexWindow(
        database,
        observedAt: _geminiTime(0).toIso8601String(),
        usedPercent: 100,
        resetsAt: _geminiTime(4).toIso8601String(),
      );
      _insertGemini(database, 0, fiveHour: 90, weekly: 100);
      final delivery = _RecordingDelivery();
      await _run(delivery, databasePath, now: _geminiTime(0));
      _insertGemini(database, 1, fiveHour: null, weekly: 100, reset: 1);
      _insertGemini(database, 2, fiveHour: 100, weekly: 100, reset: 2);
      final missing = await _run(delivery, databasePath, now: _geminiTime(2));
      expect(missing.payload['recorded'], 0);
      _insertGemini(database, 3, error: 'agy_unavailable');
      _insertGemini(database, 4, fiveHour: 90, weekly: 90);
      final failed = await _run(delivery, databasePath, now: _geminiTime(4));
      expect(failed.payload['recorded'], 0);
      _insertGemini(database, 14, fiveHour: 100, weekly: 100);
      final result = await _run(delivery, databasePath, now: _geminiTime(14));
      expect(result.payload['recorded'], 0);
      expect(delivery.messages, isEmpty);

      _insertGemini(database, 15, fiveHour: 90, weekly: 90);
      final stale = await _run(delivery, databasePath, now: _geminiTime(25));
      expect(stale.payload['recorded'], 0);
      expect(delivery.messages, isEmpty);
      database.close();
    },
  );

  test('records existing history on the first run and delivers none', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    final delivery = _RecordingDelivery();
    final result = await _run(delivery, databasePath);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'backfilled': true,
      'recorded': 1,
      'delivered': 0,
      'failed': 0,
    });
    expect(delivery.messages, isEmpty);
  });

  test('delivers a re-issue that arrives after the first run', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    final reopened = sqlite3.open(databasePath);
    _insertClaudeReissue(
      reopened,
      beforeObservedAt: '2026-08-31T10:35:00Z',
      afterObservedAt: '2026-08-31T10:40:00Z',
      beforeResetsAt: '2026-08-31T10:45:00Z',
      afterResetsAt: '2026-08-31T15:45:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery();
    final result = await _run(delivery, databasePath);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'backfilled': false,
      'recorded': 1,
      'delivered': 1,
      'failed': 0,
    });
    expect(delivery.messages, hasLength(1));
    expect(delivery.messages.single.title, contains('Claude'));
    expect(delivery.messages.single.body, contains('fiveHour'));
  });

  test('delivers nothing for a re-issue it already announced', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    final reopened = sqlite3.open(databasePath);
    _insertClaudeReissue(
      reopened,
      beforeObservedAt: '2026-08-31T10:35:00Z',
      afterObservedAt: '2026-08-31T10:40:00Z',
      beforeResetsAt: '2026-08-31T10:45:00Z',
      afterResetsAt: '2026-08-31T15:45:00Z',
    );
    reopened.close();

    await _run(_RecordingDelivery(), databasePath);

    final delivery = _RecordingDelivery();
    final result = await _run(delivery, databasePath);

    expect(result.payload, {
      'accepted': true,
      'backfilled': false,
      'recorded': 0,
      'delivered': 0,
      'failed': 0,
    });
    expect(delivery.messages, isEmpty);
  });

  test('keeps a failed delivery recorded and continues the run', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    final reopened = sqlite3.open(databasePath);
    // Two windows recover in the same observation, so a failure on the first
    // has a second delivery behind it to prove the run continued.
    _insertClaudeRow(
      reopened,
      observedAt: '2026-08-31T10:35:00Z',
      fiveHourUsed: 70,
      fiveHourResetsAt: '2026-08-31T10:45:00Z',
      sevenDayUsed: 60,
      sevenDayResetsAt: '2026-09-01T00:00:00Z',
    );
    _insertClaudeRow(
      reopened,
      observedAt: '2026-08-31T10:40:00Z',
      fiveHourUsed: 2,
      fiveHourResetsAt: '2026-08-31T15:45:00Z',
      sevenDayUsed: 1,
      sevenDayResetsAt: '2026-09-08T00:00:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery(failFirst: true);
    final result = await _run(delivery, databasePath);

    expect(result.exitCode, 0);
    expect(result.payload['recorded'], 2);
    expect(result.payload['delivered'], 1);
    expect(result.payload['failed'], 1);
    expect(delivery.messages, hasLength(2));

    // A failed delivery is not retried on the next tick.
    final second = _RecordingDelivery();
    final repeat = await _run(second, databasePath);
    expect(repeat.payload['delivered'], 0);
    expect(second.messages, isEmpty);
  });

  test('reads a database that holds one provider alone', () async {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    _insertCodexWindow(
      database,
      observedAt: '2026-08-29T21:20:00Z',
      usedPercent: 45,
      resetsAt: '2026-09-03T21:20:00Z',
    );
    _insertCodexWindow(
      database,
      observedAt: '2026-08-29T21:25:00Z',
      usedPercent: 0,
      resetsAt: '2026-09-05T21:25:00Z',
    );
    database.close();

    final result = await _run(_RecordingDelivery(), databasePath);

    expect(result.exitCode, 0);
    expect(result.payload['backfilled'], true);
    expect(result.payload['recorded'], 1);
  });

  test('delivers a Codex re-issue naming its bucket and slot', () async {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    _insertCodexWindow(
      database,
      observedAt: '2026-08-29T21:20:00Z',
      usedPercent: 45,
      resetsAt: '2026-09-03T21:20:00Z',
    );
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    final reopened = sqlite3.open(databasePath);
    _insertCodexWindow(
      reopened,
      observedAt: '2026-08-29T21:25:00Z',
      usedPercent: 0,
      resetsAt: '2026-09-05T21:25:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery();
    final result = await _run(delivery, databasePath);

    expect(result.payload['delivered'], 1);
    expect(delivery.messages.single.title, contains('Codex'));
    expect(delivery.messages.single.body, contains('codex'));
    expect(delivery.messages.single.body, contains('primary'));
  });

  test(
    'previews and delivers simultaneous Codex re-issues by account',
    () async {
      final database = sqlite3.open(databasePath);
      _createCodexSchema(database, accountScoped: true);
      _insertCodexAccountReissue(
        database,
        account: 'fixture-account-a',
        beforeOnly: true,
      );
      _insertCodexAccountReissue(
        database,
        account: 'fixture-account-b',
        beforeOnly: true,
      );
      final delivery = _RecordingDelivery();
      await _run(delivery, databasePath);
      _insertCodexAccountReissue(
        database,
        account: 'fixture-account-a',
        afterOnly: true,
      );
      _insertCodexAccountReissue(
        database,
        account: 'fixture-account-b',
        afterOnly: true,
      );

      final preview = await _run(delivery, databasePath, dryRun: true);
      expect(preview.exitCode, 0);
      expect(preview.payload['pendingTransitions'], 2);
      expect(preview.payload.toString(), isNot(contains('fixture-account')));
      expect(delivery.messages, isEmpty);
      final live = await _run(delivery, databasePath);
      expect(live.exitCode, 0);
      expect(live.payload['delivered'], 2);
      expect(delivery.messages, hasLength(2));
      expect(delivery.messages.toString(), isNot(contains('fixture-account')));
      expect(
        database.select('''
          SELECT account_key, delivered FROM quota_reissue_notifications
          ORDER BY account_key
        '''),
        [
          {'account_key': 'fixture-account-a', 'delivered': 1},
          {'account_key': 'fixture-account-b', 'delivered': 1},
        ],
      );
      final repeat = await _run(delivery, databasePath);
      expect(repeat.payload['delivered'], 0);
      final repeatPreview = await _run(delivery, databasePath, dryRun: true);
      expect(repeatPreview.payload['pendingTransitions'], 0);
      database.close();
    },
  );

  test('preserves a legacy claim without an account across preview and upgrade', () async {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database, accountScoped: true);
    _insertCodexAccountReissue(database, account: 'fixture-account-a');
    _insertCodexAccountReissue(database, account: 'fixture-account-b');
    database.execute('''
      CREATE TABLE quota_reissue_notifications (
        provider TEXT NOT NULL,
        window_key TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        notified_at_ms INTEGER NOT NULL,
        delivered INTEGER NOT NULL,
        PRIMARY KEY (provider, window_key, observed_at_ms)
      )
    ''');
    final eventTime = _ms('2026-08-29T21:25:00Z');
    database.execute(
      "INSERT INTO quota_reissue_notifications VALUES ('codex', 'codex:primary', ?, ?, 1)",
      [eventTime, eventTime],
    );
    final before = File(databasePath).readAsBytesSync();
    final delivery = _RecordingDelivery();
    final preview = await _run(delivery, databasePath, dryRun: true);
    expect(preview.exitCode, 0);
    expect(preview.payload['pendingTransitions'], 0);
    expect(File(databasePath).readAsBytesSync(), before);
    final live = await _run(delivery, databasePath);
    expect(live.exitCode, 0);
    expect(live.payload['recorded'], 0);
    expect(delivery.messages, isEmpty);
    final rows = database.select(
      'SELECT provider, window_key, observed_at_ms, notified_at_ms, delivered '
      'FROM quota_reissue_notifications',
    );
    expect(rows.single, {
      'provider': 'codex',
      'window_key': 'codex:primary',
      'observed_at_ms': eventTime,
      'notified_at_ms': eventTime,
      'delivered': 1,
    });
    final after = await _run(delivery, databasePath, dryRun: true);
    expect(after.payload['pendingTransitions'], 0);
    database.close();
  });

  test('keeps the session key and the database path out of the text', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    final reopened = sqlite3.open(databasePath);
    _insertClaudeReissue(
      reopened,
      beforeObservedAt: '2026-08-31T10:35:00Z',
      afterObservedAt: '2026-08-31T10:40:00Z',
      beforeResetsAt: '2026-08-31T10:45:00Z',
      afterResetsAt: '2026-08-31T15:45:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery();
    await _run(delivery, databasePath);

    final text =
        '${delivery.messages.single.title} ${delivery.messages.single.body}';
    expect(text, isNot(contains(_sessionKey)));
    expect(text, isNot(contains('/')));
    expect(text, isNot(contains(temporaryDirectory.path)));
  });

  test('rounds a percentage that carries float noise', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    // The live database stores this exact value for a real Claude re-issue,
    // and an unrounded render would put 56.00000000000001% on the screen.
    final reopened = sqlite3.open(databasePath);
    _insertClaudeRow(
      reopened,
      observedAt: '2026-08-31T10:35:00Z',
      fiveHourUsed: 56.00000000000001,
      fiveHourResetsAt: '2026-08-31T10:45:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    _insertClaudeRow(
      reopened,
      observedAt: '2026-08-31T10:40:00Z',
      fiveHourUsed: 1,
      fiveHourResetsAt: '2026-08-31T15:45:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery();
    await _run(delivery, databasePath);

    expect(delivery.messages.single.body, contains('56%'));
    expect(delivery.messages.single.body, isNot(contains('56.0')));
  });

  test('keeps one decimal place on a fractional percentage', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    await _run(_RecordingDelivery(), databasePath);

    final reopened = sqlite3.open(databasePath);
    _insertClaudeReissue(
      reopened,
      beforeObservedAt: '2026-08-31T10:35:00Z',
      afterObservedAt: '2026-08-31T10:40:00Z',
      beforeResetsAt: '2026-08-31T10:45:00Z',
      afterResetsAt: '2026-08-31T15:45:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery();
    await _run(delivery, databasePath);

    expect(delivery.messages.single.body, contains('72.5%'));
  });

  test('creates the table and its rows in one transaction', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeReissue(database);
    database.close();

    final result = await _run(_RecordingDelivery(), databasePath);
    expect(result.payload['backfilled'], true);

    // The table's existence is what later runs read as "the backfill
    // finished", so it must never appear without the rows it recorded.
    final reopened = sqlite3.open(databasePath);
    final rows = reopened.select(
      'SELECT provider, window_key FROM quota_reissue_notifications',
    );
    reopened.close();
    expect(rows, hasLength(1));
    expect(rows.single['window_key'], 'fiveHour');
  });

  test('delivers the first re-issue after a backfill found none', () async {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // One observation cannot form a re-issue, so the backfill records nothing
    // and leaves the table empty. The next re-issue is still the first real
    // one and has to be announced rather than swallowed.
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T00:00:00Z',
      fiveHourUsed: 72.5,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    database.close();

    final first = await _run(_RecordingDelivery(), databasePath);
    expect(first.payload['backfilled'], true);
    expect(first.payload['recorded'], 0);

    final reopened = sqlite3.open(databasePath);
    _insertClaudeRow(
      reopened,
      observedAt: '2026-08-31T00:05:00Z',
      fiveHourUsed: 3,
      fiveHourResetsAt: '2026-08-31T10:45:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    reopened.close();

    final delivery = _RecordingDelivery();
    final second = await _run(delivery, databasePath);

    expect(second.payload['backfilled'], false);
    expect(second.payload['delivered'], 1);
    expect(delivery.messages, hasLength(1));
  });

  test('rejects a relative database path', () async {
    final result = await _run(_RecordingDelivery(), 'relative/quota.sqlite');

    expect(result.exitCode, 64);
    expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
  });

  test('reports a missing database without exposing its path', () async {
    final result = await _run(
      _RecordingDelivery(),
      '${temporaryDirectory.path}/absent.sqlite',
    );

    expect(result.exitCode, 1);
    expect(result.payload, {'accepted': false, 'error': 'notification_failed'});
  });
}

Future<NotifyQuotaReissuesCommandResult> _run(
  QuotaNotificationDelivery delivery,
  String databasePath, {
  bool dryRun = false,
  DateTime? now,
}) {
  return NotifyQuotaReissuesCommand(
    delivery: delivery,
    clock: () => now ?? DateTime.parse('2026-09-03T00:00:00Z'),
  ).run(['--json', '--database', databasePath, if (dryRun) '--dry-run']);
}

const _sessionKey = 'session-key-for-test-only';

final class _RecordingDelivery implements QuotaNotificationDelivery {
  _RecordingDelivery({this.failFirst = false});

  final bool failFirst;
  final List<({String title, String body})> messages = [];
  var available = true;
  var availabilityChecks = 0;

  @override
  Future<bool> isAvailable() async {
    availabilityChecks++;
    return available;
  }

  @override
  Future<bool> deliver({required String title, required String body}) async {
    messages.add((title: title, body: body));
    return !(failFirst && messages.length == 1);
  }
}

void _createClaudeSchema(Database database) {
  database.execute('''
    CREATE TABLE quota_snapshots (
      id INTEGER PRIMARY KEY,
      provider TEXT NOT NULL,
      session_key TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      five_hour_used_percentage REAL,
      five_hour_resets_at_ms INTEGER,
      seven_day_used_percentage REAL,
      seven_day_resets_at_ms INTEGER
    )
  ''');
}

void _createCodexSchema(Database database, {bool accountScoped = false}) {
  database.execute('''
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
      ${accountScoped ? 'account_key TEXT NOT NULL,' : ''}
      PRIMARY KEY (provider, observed_at_ms, bucket_key, window_slot${accountScoped ? ', account_key' : ''})
    )
  ''');
}

void _insertClaudeReissue(
  Database database, {
  String beforeObservedAt = '2026-08-31T00:00:00Z',
  String afterObservedAt = '2026-08-31T00:05:00Z',
  String beforeResetsAt = '2026-08-31T05:40:00Z',
  String afterResetsAt = '2026-08-31T10:45:00Z',
}) {
  _insertClaudeRow(
    database,
    observedAt: beforeObservedAt,
    fiveHourUsed: 72.5,
    fiveHourResetsAt: beforeResetsAt,
    sevenDayUsed: 43,
    sevenDayResetsAt: '2026-09-04T12:00:00Z',
  );
  _insertClaudeRow(
    database,
    observedAt: afterObservedAt,
    fiveHourUsed: 3,
    fiveHourResetsAt: afterResetsAt,
    sevenDayUsed: 43,
    sevenDayResetsAt: '2026-09-04T12:00:00Z',
  );
}

void _insertClaudeRow(
  Database database, {
  required String observedAt,
  required double? fiveHourUsed,
  required String? fiveHourResetsAt,
  required double sevenDayUsed,
  required String sevenDayResetsAt,
}) {
  database.execute(
    '''
      INSERT INTO quota_snapshots (
        provider, session_key, observed_at_ms,
        five_hour_used_percentage, five_hour_resets_at_ms,
        seven_day_used_percentage, seven_day_resets_at_ms
      ) VALUES ('claude', ?, ?, ?, ?, ?, ?)
    ''',
    [
      _sessionKey,
      _ms(observedAt),
      fiveHourUsed,
      fiveHourResetsAt == null ? null : _ms(fiveHourResetsAt),
      sevenDayUsed,
      _ms(sevenDayResetsAt),
    ],
  );
}

void _insertCodexWindow(
  Database database, {
  required String observedAt,
  required double usedPercent,
  required String resetsAt,
  String? account,
}) {
  database.execute(
    '''
      INSERT INTO account_quota_window_snapshots (
        provider, observed_at_ms, bucket_key, window_slot,
        used_percent, window_duration_mins, resets_at_ms${account == null ? '' : ', account_key'}
      ) VALUES ('codex', ?, 'codex', 'primary', ?, 10080, ?${account == null ? '' : ', ?'})
    ''',
    [_ms(observedAt), usedPercent, _ms(resetsAt), if (account != null) account],
  );
}

void _insertCodexAccountReissue(
  Database database, {
  required String account,
  bool beforeOnly = false,
  bool afterOnly = false,
}) {
  if (!afterOnly) {
    _insertCodexWindow(
      database,
      observedAt: '2026-08-29T21:20:00Z',
      usedPercent: 80,
      resetsAt: '2026-09-03T21:20:00Z',
      account: account,
    );
  }
  if (!beforeOnly) {
    _insertCodexWindow(
      database,
      observedAt: '2026-08-29T21:25:00Z',
      usedPercent: 0,
      resetsAt: '2026-09-05T21:25:00Z',
      account: account,
    );
  }
}

int _ms(String timestamp) => DateTime.parse(timestamp).millisecondsSinceEpoch;

Database _openAntigravityFixture(String databasePath) {
  final database = sqlite3.open(databasePath);
  database.execute('''
    CREATE TABLE antigravity_snapshots (
      observed_at_ms INTEGER PRIMARY KEY,
      source TEXT NOT NULL,
      error TEXT,
      five_hour_used REAL,
      five_hour_reset INTEGER,
      weekly_used REAL,
      weekly_reset INTEGER
    )
  ''');
  return database;
}

DateTime _geminiTime(int minute) => DateTime.utc(2026, 12, 14, 8, minute);

void _insertGemini(
  Database database,
  int minute, {
  double? fiveHour,
  double? weekly,
  int? reset,
  String? error,
}) {
  final boundary = reset == null
      ? null
      : _geminiTime(30 + reset).millisecondsSinceEpoch;
  database.execute(
    "INSERT INTO antigravity_snapshots VALUES (?, 'agy', ?, ?, ?, ?, ?)",
    [
      _geminiTime(minute).millisecondsSinceEpoch,
      error,
      fiveHour,
      boundary,
      weekly,
      boundary,
    ],
  );
}
