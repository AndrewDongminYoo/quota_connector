import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'inspect-resets-cli-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('reports a Codex re-issue and ignores a sliding window', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    // Usage climbs, then the window is re-issued early, then the boundary
    // slides forward by the sampling interval without any usage.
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
    _insertCodexWindow(
      database,
      observedAt: '2026-08-29T21:30:00Z',
      usedPercent: 0,
      resetsAt: '2026-09-05T21:30:00Z',
    );
    database.close();

    final result = await _runCli([
      'inspect-resets',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'resets': {
        'claude': null,
        'codex': [
          {
            'observedAt': '2026-08-29T21:25:00.000Z',
            'bucketKey': 'codex',
            'windowSlot': 'primary',
            'previousUsedPercent': 45.0,
            'usedPercent': 0.0,
            'resetShiftMinutes': 2880,
            'windowMinutes': 10080,
            'predictedResetAt': '2026-09-03T21:20:00.000Z',
            'early': true,
          },
        ],
      },
    });
  });

  test('reports a Claude re-issue for the window that recovered', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T00:00:00Z',
      fiveHourUsed: 72.5,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T00:05:00Z',
      fiveHourUsed: 3,
      fiveHourResetsAt: '2026-08-31T10:45:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    database.close();

    final result = await _runCli([
      'inspect-resets',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'resets': {
        'claude': [
          {
            'observedAt': '2026-08-31T00:05:00.000Z',
            'window': 'fiveHour',
            'previousUsedPercent': 72.5,
            'usedPercent': 3.0,
            'resetShiftMinutes': 300,
            'predictedResetAt': '2026-08-31T05:40:00.000Z',
            'early': true,
          },
        ],
        'codex': null,
      },
    });
  });

  test('ignores usage decay inside an unchanged Claude window', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // A trailing window sheds old usage, so the percentage falls while the
    // boundary stays exactly where it was. That is not a re-issue.
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T04:03:56Z',
      fiveHourUsed: 45,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
      sevenDayUsed: 26,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T04:08:56Z',
      fiveHourUsed: 36,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
      sevenDayUsed: 24,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    database.close();

    final result = await _runCli([
      'inspect-resets',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'resets': {'claude': <Object?>[], 'codex': null},
    });
  });

  test('detects a re-issue across a payload that omitted the window', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // The status line drops the five-hour window at the moment it resets, so
    // the observation that carries the boundary move has no percentage at all.
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T05:35:00Z',
      fiveHourUsed: 72,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
      sevenDayUsed: 31,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T05:40:00Z',
      fiveHourUsed: null,
      fiveHourResetsAt: null,
      sevenDayUsed: 32,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T05:45:00Z',
      fiveHourUsed: 2,
      fiveHourResetsAt: '2026-08-31T10:40:00Z',
      sevenDayUsed: 32,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    database.close();

    final result = await _runCli([
      'inspect-resets',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'resets': {
        'claude': [
          {
            'observedAt': '2026-08-31T05:45:00.000Z',
            'window': 'fiveHour',
            'previousUsedPercent': 72.0,
            'usedPercent': 2.0,
            'resetShiftMinutes': 290,
            'predictedResetAt': '2026-08-31T05:40:00.000Z',
            'early': false,
          },
        ],
        'codex': null,
      },
    });
  });

  test('marks a recovery after a long gap as not early', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // Nothing was captured for days, so the boundary the older observation
    // advertised is long past and its recovery cannot be called early.
    _insertClaudeRow(
      database,
      observedAt: '2026-08-27T12:26:50Z',
      fiveHourUsed: 72.5,
      fiveHourResetsAt: '2026-08-26T05:40:00Z',
      sevenDayUsed: 43,
      sevenDayResetsAt: '2026-08-30T00:00:00Z',
    );
    _insertClaudeRow(
      database,
      observedAt: '2026-08-31T02:50:28Z',
      fiveHourUsed: 27,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
      sevenDayUsed: 23,
      sevenDayResetsAt: '2026-09-04T12:00:00Z',
    );
    database.close();

    final result = await _runCli([
      'inspect-resets',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    final claude =
        (jsonDecode(result.stdout) as Map)['resets']['claude'] as List;
    expect(claude, hasLength(2));
    expect(claude.every((event) => (event as Map)['early'] == false), isTrue);
  });

  test('requires the explicit JSON output flag', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    database.close();

    final result = await _runCli([
      'inspect-resets',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 64);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'invalid_input',
    });
  });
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
      ) VALUES ('claude', 'session-key-for-test-only', ?, ?, ?, ?, ?)
    ''',
    [
      _ms(observedAt),
      fiveHourUsed,
      fiveHourResetsAt == null ? null : _ms(fiveHourResetsAt),
      sevenDayUsed,
      _ms(sevenDayResetsAt),
    ],
  );
}

int _ms(String timestamp) => DateTime.parse(timestamp).millisecondsSinceEpoch;

Future<_CliResult> _runCli(List<String> arguments) async {
  final process = await Process.start(Platform.resolvedExecutable, [
    'run',
    'bin/quota_connector.dart',
    ...arguments,
  ], workingDirectory: Directory.current.path);
  await process.stdin.close();

  final standardOutput = process.stdout.transform(utf8.decoder).join();
  final standardError = process.stderr.transform(utf8.decoder).join();

  return _CliResult(
    exitCode: await process.exitCode,
    stdout: await standardOutput,
    stderr: await standardError,
  );
}

final class _CliResult {
  const _CliResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}
