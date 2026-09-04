import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'inspect-latest-cli-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test(
    'returns the latest provider observations without changing the database',
    () async {
      final databasePath = _defaultDatabasePath(temporaryDirectory.path);
      final databaseFile = File(databasePath);
      await databaseFile.parent.create(recursive: true);
      final database = sqlite3.open(databasePath);
      _createSchema(database);
      database.execute(
        '''
        INSERT INTO quota_snapshots (
          provider,
          session_key,
          observed_at_ms,
          five_hour_used_percentage,
          five_hour_resets_at_ms,
          seven_day_used_percentage,
          seven_day_resets_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
      ''',
        [
          'claude',
          'older-session-key',
          DateTime.parse('2026-08-28T00:00:00Z').millisecondsSinceEpoch,
          72.5,
          DateTime.parse('2026-08-28T01:00:00Z').millisecondsSinceEpoch,
          43.0,
          DateTime.parse('2026-08-30T00:00:00Z').millisecondsSinceEpoch,
        ],
      );
      database.execute(
        '''
        INSERT INTO quota_snapshots (
          provider,
          session_key,
          observed_at_ms,
          five_hour_used_percentage,
          five_hour_resets_at_ms,
          seven_day_used_percentage,
          seven_day_resets_at_ms
        ) VALUES (?, ?, ?, NULL, NULL, NULL, NULL)
      ''',
        [
          'claude',
          'latest-session-key',
          DateTime.parse('2026-08-28T01:02:03Z').millisecondsSinceEpoch,
        ],
      );
      database.execute(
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
          DateTime.parse('2026-08-28T01:01:00Z').millisecondsSinceEpoch,
          '0.149.0',
          'ignored-older-bucket',
          'ignored-older-bucket',
          null,
          'primary',
          99.0,
          60,
          null,
        ],
      );
      for (final row in [
        [
          'codex',
          DateTime.parse('2026-08-28T01:03:04Z').millisecondsSinceEpoch,
          '0.150.0',
          'codex_other',
          null,
          'Other quota',
          'secondary',
          4.0,
          null,
          null,
        ],
        [
          'codex',
          DateTime.parse('2026-08-28T01:03:04Z').millisecondsSinceEpoch,
          '0.150.0',
          'codex',
          'codex',
          null,
          'primary',
          12.0,
          300,
          DateTime.parse('2026-08-28T06:03:04Z').millisecondsSinceEpoch,
        ],
      ]) {
        database.execute('''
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
        ''', row);
      }
      database.close();
      final bytesBeforeInspection = await databaseFile.readAsBytes();

      final result = await _runCli([
        'inspect-latest',
        '--json',
      ], homeDirectory: temporaryDirectory.path);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(jsonDecode(result.stdout), {
        'accepted': true,
        'providers': {
          'claude': {
            'observedAt': '2026-08-28T01:02:03.000Z',
            'fiveHour': null,
            'sevenDay': null,
          },
          'codex': {
            'observedAt': '2026-08-28T01:03:04.000Z',
            'windows': [
              {
                'sourceVersion': '0.150.0',
                'bucketKey': 'codex',
                'limitId': 'codex',
                'limitName': null,
                'windowSlot': 'primary',
                'usedPercent': 12.0,
                'windowDurationMins': 300,
                'resetsAt': '2026-08-28T06:03:04.000Z',
              },
              {
                'sourceVersion': '0.150.0',
                'bucketKey': 'codex_other',
                'limitId': null,
                'limitName': 'Other quota',
                'windowSlot': 'secondary',
                'usedPercent': 4.0,
                'windowDurationMins': null,
                'resetsAt': null,
              },
            ],
          },
        },
      });
      expect(result.stdout, isNot(contains('session-key')));
      expect(await databaseFile.readAsBytes(), bytesBeforeInspection);
    },
  );

  test('returns null for providers that have no stored observations', () async {
    final databasePath = '${temporaryDirectory.path}/empty.sqlite';
    final database = sqlite3.open(databasePath);
    _createSchema(database);
    database.close();

    final result = await _runCli([
      'inspect-latest',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'providers': {'claude': null, 'codex': null},
    });
  });

  test(
    'reports a degraded Codex fallback capture with its safe status',
    () async {
      final databasePath = '${temporaryDirectory.path}/degraded.sqlite';
      final database = sqlite3.open(databasePath);
      _createCodexSchema(database);
      _createCodexCaptureSchema(database);
      database.execute(
        '''
        INSERT INTO account_quota_capture_attempts (
          provider,
          observed_at_ms,
          source_version,
          status,
          error_category
        ) VALUES (?, ?, ?, ?, ?)
      ''',
        [
          'codex',
          DateTime.parse('2026-08-28T04:05:06Z').millisecondsSinceEpoch,
          '0.150.1',
          'degraded',
          'codex_multi_bucket_contract_invalid',
        ],
      );
      database.execute(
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
          DateTime.parse('2026-08-28T04:05:06Z').millisecondsSinceEpoch,
          '0.150.1',
          'codex',
          'codex',
          null,
          'primary',
          32.0,
          15,
          DateTime.parse('2026-08-28T04:20:00Z').millisecondsSinceEpoch,
        ],
      );
      database.close();

      final result = await _runCli([
        'inspect-latest',
        '--json',
        '--database',
        databasePath,
      ]);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(jsonDecode(result.stdout), {
        'accepted': true,
        'providers': {
          'claude': null,
          'codex': {
            'observedAt': '2026-08-28T04:05:06.000Z',
            'capture': {
              'status': 'degraded',
              'sourceVersion': '0.150.1',
              'error': 'codex_multi_bucket_contract_invalid',
            },
            'windows': [
              {
                'sourceVersion': '0.150.1',
                'bucketKey': 'codex',
                'limitId': 'codex',
                'limitName': null,
                'windowSlot': 'primary',
                'usedPercent': 32.0,
                'windowDurationMins': 15,
                'resetsAt': '2026-08-28T04:20:00.000Z',
              },
            ],
          },
        },
      });
    },
  );

  test(
    'reports a failed Codex capture without inferred quota windows',
    () async {
      final databasePath = '${temporaryDirectory.path}/failed.sqlite';
      final database = sqlite3.open(databasePath);
      _createCodexCaptureSchema(database);
      database.execute(
        '''
        INSERT INTO account_quota_capture_attempts (
          provider,
          observed_at_ms,
          source_version,
          status,
          error_category
        ) VALUES (?, ?, ?, ?, ?)
      ''',
        [
          'codex',
          DateTime.parse('2026-08-28T05:06:07Z').millisecondsSinceEpoch,
          '0.150.1',
          'failed',
          'codex_contract_invalid',
        ],
      );
      database.close();

      final result = await _runCli([
        'inspect-latest',
        '--json',
        '--database',
        databasePath,
      ]);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(jsonDecode(result.stdout), {
        'accepted': true,
        'providers': {
          'claude': null,
          'codex': {
            'observedAt': '2026-08-28T05:06:07.000Z',
            'capture': {
              'status': 'failed',
              'sourceVersion': '0.150.1',
              'error': 'codex_contract_invalid',
            },
            'windows': null,
          },
        },
      });
    },
  );

  test('returns a Claude observation when the Codex table is absent', () async {
    final databasePath = '${temporaryDirectory.path}/claude-only.sqlite';
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    database.execute(
      '''
        INSERT INTO quota_snapshots (
          provider,
          session_key,
          observed_at_ms
        ) VALUES (?, ?, ?)
      ''',
      [
        'claude',
        'session-key',
        DateTime.parse('2026-08-28T02:03:04Z').millisecondsSinceEpoch,
      ],
    );
    database.close();

    final result = await _runCli([
      'inspect-latest',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'providers': {
        'claude': {
          'observedAt': '2026-08-28T02:03:04.000Z',
          'fiveHour': null,
          'sevenDay': null,
        },
        'codex': null,
      },
    });
  });

  test('returns a Codex observation when the Claude table is absent', () async {
    final databasePath = '${temporaryDirectory.path}/codex-only.sqlite';
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    database.execute(
      '''
        INSERT INTO account_quota_window_snapshots (
          provider,
          observed_at_ms,
          source_version,
          bucket_key,
          limit_id,
          window_slot,
          used_percent,
          window_duration_mins
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        'codex',
        DateTime.parse('2026-08-28T03:04:05Z').millisecondsSinceEpoch,
        '0.150.0',
        'codex',
        'codex',
        'primary',
        7.0,
        10080,
      ],
    );
    database.close();

    final result = await _runCli([
      'inspect-latest',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'providers': {
        'claude': null,
        'codex': {
          'observedAt': '2026-08-28T03:04:05.000Z',
          'windows': [
            {
              'sourceVersion': '0.150.0',
              'bucketKey': 'codex',
              'limitId': 'codex',
              'limitName': null,
              'windowSlot': 'primary',
              'usedPercent': 7.0,
              'windowDurationMins': 10080,
              'resetsAt': null,
            },
          ],
        },
      },
    });
  });

  test('does not create a missing default database', () async {
    final databasePath = _defaultDatabasePath(temporaryDirectory.path);

    final result = await _runCli([
      'inspect-latest',
      '--json',
    ], homeDirectory: temporaryDirectory.path);

    expect(result.exitCode, 1);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'inspection_failed',
    });
    expect(File(databasePath).existsSync(), isFalse);
  });

  test('reports malformed stored values as an inspection failure', () async {
    final databasePath = '${temporaryDirectory.path}/malformed.sqlite';
    final database = sqlite3.open(databasePath);
    _createSchema(database);
    database.execute(
      '''
        INSERT INTO quota_snapshots (
          provider,
          session_key,
          observed_at_ms
        ) VALUES (?, ?, ?)
      ''',
      ['claude', 'session-key', 'not-an-integer'],
    );
    database.close();

    final result = await _runCli([
      'inspect-latest',
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 1);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'inspection_failed',
    });
  });

  test(
    'reports an out-of-range stored timestamp as an inspection failure',
    () async {
      final databasePath = '${temporaryDirectory.path}/out-of-range.sqlite';
      final database = sqlite3.open(databasePath);
      _createClaudeSchema(database);
      database.execute(
        '''
        INSERT INTO quota_snapshots (
          provider,
          session_key,
          observed_at_ms
        ) VALUES (?, ?, ?)
      ''',
        ['claude', 'session-key', 9223372036854775807],
      );
      database.close();

      final result = await _runCli([
        'inspect-latest',
        '--json',
        '--database',
        databasePath,
      ]);

      expect(result.exitCode, 1);
      expect(jsonDecode(result.stdout), {
        'accepted': false,
        'error': 'inspection_failed',
      });
    },
  );

  test('runs against a database holding the status tables alone', () async {
    final databasePath = _defaultDatabasePath(temporaryDirectory.path);
    await File(databasePath).parent.create(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('''
      CREATE TABLE provider_status_poll_attempts (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        status TEXT NOT NULL,
        error_category TEXT,
        PRIMARY KEY (provider, observed_at_ms)
      )
    ''');
    database.execute('''
      INSERT INTO provider_status_poll_attempts VALUES ('codex', 1, 'complete', NULL)
    ''');
    database.close();

    final result = await _runCli([
      'inspect-latest',
      '--json',
    ], homeDirectory: temporaryDirectory.path);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'providers': {'claude': null, 'codex': null},
    });
  });

  test('requires the explicit JSON output flag', () async {
    final result = await _runCli(['inspect-latest']);

    expect(result.exitCode, 64);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'invalid_input',
    });
  });
}

void _createSchema(Database database) {
  _createClaudeSchema(database);
  _createCodexSchema(database);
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

void _createCodexCaptureSchema(Database database) {
  database.execute('''
    CREATE TABLE account_quota_capture_attempts (
      provider TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      source_version TEXT,
      status TEXT NOT NULL,
      error_category TEXT,
      PRIMARY KEY (provider, observed_at_ms)
    )
  ''');
}

String _defaultDatabasePath(String homeDirectory) {
  return '$homeDirectory/.local/state/quota_connector/quota.sqlite3';
}

Future<_CliResult> _runCli(
  List<String> arguments, {
  String? homeDirectory,
}) async {
  final process = await Process.start(
    Platform.resolvedExecutable,
    ['run', 'bin/quota_connector.dart', ...arguments],
    workingDirectory: Directory.current.path,
    environment: homeDirectory == null ? null : {'HOME': homeDirectory},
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
