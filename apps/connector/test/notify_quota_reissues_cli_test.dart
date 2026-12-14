import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// The suite exercises the preview and silent backfill paths.
void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'notify-quota-reissues-cli-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('records stored history on the first run and delivers none', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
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
    _insertRow(
      database,
      observedAt: '2026-08-31T00:00:00Z',
      fiveHourUsed: 72.5,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
    );
    _insertRow(
      database,
      observedAt: '2026-08-31T00:05:00Z',
      fiveHourUsed: 3,
      fiveHourResetsAt: '2026-08-31T10:45:00Z',
    );
    database.close();

    final preview = await _runCli([
      'notify-quota-reissues',
      '--json',
      '--database',
      databasePath,
      '--dry-run',
    ]);
    expect(preview.exitCode, 0, reason: preview.stderr);
    expect(jsonDecode(preview.stdout), {
      'accepted': true,
      'dryRun': true,
      'pendingTransitions': 0,
      'suppressedTransitions': 1,
    });

    final result = await _runCli([
      'notify-quota-reissues',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'backfilled': true,
      'recorded': 1,
      'delivered': 0,
      'failed': 0,
    });

    final reopened = sqlite3.open(databasePath);
    final rows = reopened.select(
      'SELECT provider, window_key, delivered FROM quota_reissue_notifications',
    );
    reopened.close();
    expect(rows.single['provider'], 'claude');
    expect(rows.single['window_key'], 'fiveHour');
    expect(rows.single['delivered'], 0);
  });

  test('requires the explicit JSON output flag', () async {
    final result = await _runCli([
      'notify-quota-reissues',
      '--database',
      '${temporaryDirectory.path}/quota.sqlite',
    ]);

    expect(result.exitCode, 64);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'invalid_input',
    });
  });

  test('delivers a new re-issue through the configured QuotaBar app', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final database = sqlite3.open(databasePath);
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
    _insertRow(
      database,
      observedAt: '2026-08-31T00:00:00Z',
      fiveHourUsed: 72.5,
      fiveHourResetsAt: '2026-08-31T05:40:00Z',
    );
    final appPath = '${temporaryDirectory.path}/Fixture QuotaBar.app';
    final executable = File('$appPath/Contents/MacOS/QuotaBar');
    executable.parent.createSync(recursive: true);
    executable.writeAsStringSync(r'''#!/bin/sh
if [ "$1" = --notification-status ]; then
  exit 0
fi
if [ "$1" = --deliver-notification ]; then
  exec cat > "$QUOTA_TEST_PAYLOAD"
fi
exit 64
''');
    final chmod = await Process.run('/bin/chmod', ['+x', executable.path]);
    expect(chmod.exitCode, 0, reason: chmod.stderr);
    final payload = File('${temporaryDirectory.path}/notification.json');
    final arguments = [
      'notify-quota-reissues',
      '--json',
      '--database',
      databasePath,
    ];
    final environment = {
      'QUOTA_BAR_APP': appPath,
      'QUOTA_TEST_PAYLOAD': payload.path,
    };
    final baseline = await _runCli(arguments, environment: environment);
    expect(baseline.exitCode, 0, reason: baseline.stderr);
    expect(payload.existsSync(), false);
    _insertRow(
      database,
      observedAt: '2026-08-31T00:05:00Z',
      fiveHourUsed: 3,
      fiveHourResetsAt: '2026-08-31T10:45:00Z',
    );
    database.close();

    final result = await _runCli(arguments, environment: environment);
    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'backfilled': false,
      'recorded': 1,
      'delivered': 1,
      'failed': 0,
    });
    expect(jsonDecode(payload.readAsStringSync()), {
      'title': 'Claude quota re-issued',
      'body': 'fiveHour went from 72.5% to 3%. It arrived before the predicted reset.',
    });
  });
}

void _insertRow(
  Database database, {
  required String observedAt,
  required double fiveHourUsed,
  required String fiveHourResetsAt,
}) {
  database.execute(
    '''
      INSERT INTO quota_snapshots (
        provider, session_key, observed_at_ms,
        five_hour_used_percentage, five_hour_resets_at_ms,
        seven_day_used_percentage, seven_day_resets_at_ms
      ) VALUES ('claude', 'session-key-for-test-only', ?, ?, ?, 43, ?)
    ''',
    [
      _ms(observedAt),
      fiveHourUsed,
      _ms(fiveHourResetsAt),
      _ms('2026-09-04T12:00:00Z'),
    ],
  );
}

int _ms(String timestamp) => DateTime.parse(timestamp).millisecondsSinceEpoch;

Future<_CliResult> _runCli(
  List<String> arguments, {
  Map<String, String>? environment,
}) async {
  final process = await Process.start(
    Platform.resolvedExecutable,
    ['run', 'bin/quota_connector.dart', ...arguments],
    workingDirectory: Directory.current.path,
    environment: environment,
  );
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
