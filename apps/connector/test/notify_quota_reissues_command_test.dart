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
  String databasePath,
) {
  return NotifyQuotaReissuesCommand(
    delivery: delivery,
    clock: () => DateTime.parse('2026-09-03T00:00:00Z'),
  ).run(['--json', '--database', databasePath]);
}

const _sessionKey = 'session-key-for-test-only';

final class _RecordingDelivery implements QuotaNotificationDelivery {
  _RecordingDelivery({this.failFirst = false});

  final bool failFirst;
  final List<({String title, String body})> messages = [];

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

void _createCodexSchema(Database database) {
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
      PRIMARY KEY (provider, observed_at_ms, bucket_key, window_slot)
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
}) {
  database.execute(
    '''
      INSERT INTO account_quota_window_snapshots (
        provider, observed_at_ms, bucket_key, window_slot,
        used_percent, window_duration_mins, resets_at_ms
      ) VALUES ('codex', ?, 'codex', 'primary', ?, 10080, ?)
    ''',
    [_ms(observedAt), usedPercent, _ms(resetsAt)],
  );
}

int _ms(String timestamp) => DateTime.parse(timestamp).millisecondsSinceEpoch;
