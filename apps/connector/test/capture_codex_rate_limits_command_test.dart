import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/quota_connector.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'support/fake_codex_process.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'capture-codex-command-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('persists one normalized response and reports its row count', () async {
    final command = CaptureCodexRateLimitsCommand(
      readRateLimits: () async => _completeSnapshot(),
    );

    final result = await command.run(['--database', databasePath]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'provider': 'codex',
      'persistedRows': 2,
      'sourceVersion': '0.150.0',
      'captureStatus': 'complete',
    });

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT provider, source_version, bucket_key, window_slot
      FROM account_quota_window_snapshots
      ORDER BY window_slot
    ''');
    expect(rows, hasLength(2));
    expect(rows.first['provider'], 'codex');
    expect(rows.first['source_version'], '0.150.0');
    expect(rows.first['bucket_key'], 'codex');
    expect(rows.map((row) => row['window_slot']).toSet(), {
      'primary',
      'secondary',
    });
  });

  test('reports a successful zero-row snapshot', () async {
    final command = CaptureCodexRateLimitsCommand(
      readRateLimits: () async => _emptySnapshot(),
    );

    final result = await command.run(['--database', databasePath]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'provider': 'codex',
      'persistedRows': 0,
      'sourceVersion': '0.150.0',
      'captureStatus': 'complete',
    });

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final count = database.select('''
      SELECT count(*) AS count
      FROM account_quota_window_snapshots
    ''').single['count'];
    expect(count, 0);
  });

  test('rejects a non-absolute database path before reading Codex', () async {
    var readCalled = false;
    final command = CaptureCodexRateLimitsCommand(
      readRateLimits: () async {
        readCalled = true;
        return _emptySnapshot();
      },
    );

    final result = await command.run(['--database', 'relative.sqlite']);

    expect(result.exitCode, 64);
    expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
    expect(readCalled, isFalse);
  });

  test('records a failed capture without quota rows', () async {
    final command = CaptureCodexRateLimitsCommand(
      readRateLimits: () async {
        throw const CodexCaptureFailure(
          'codex_contract_invalid',
          sourceVersion: '0.150.1',
        );
      },
      clock: () => DateTime.parse('2026-08-27T01:00:00Z'),
    );

    final result = await command.run(['--database', databasePath]);

    expect(result.exitCode, 1);
    expect(result.payload, {
      'accepted': false,
      'error': 'codex_contract_invalid',
    });
    expect(File(databasePath).existsSync(), isTrue);

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final attempt = database.select('''
      SELECT observed_at_ms, source_version, status, error_category
      FROM account_quota_capture_attempts
    ''').single;
    expect(attempt['observed_at_ms'], 1787792400000);
    expect(attempt['source_version'], '0.150.1');
    expect(attempt['status'], 'failed');
    expect(attempt['error_category'], 'codex_contract_invalid');
    final snapshotCount = database.select('''
      SELECT count(*) AS count
      FROM account_quota_window_snapshots
    ''').single['count'];
    expect(snapshotCount, 0);
  });

  for (final scenario in [
    (
      name: 'a version retry succeeds',
      retrySucceeds: true,
      sourceVersion: '0.150.0',
      status: 'complete',
      errorCategory: null,
    ),
    (
      name: 'both version probes time out',
      retrySucceeds: false,
      sourceVersion: null,
      status: 'failed',
      errorCategory: 'codex_version_timed_out',
    ),
  ]) {
    test('records one attempt when ${scenario.name}', () async {
      final launcher = FakeCodexProcessLauncher([
        FakeCodexProcessHandle(),
        FakeCodexProcessHandle(
          onCloseStdin: scenario.retrySucceeds
              ? (process) {
                  process.emitStdout('codex-cli 0.150.0\n');
                  process.exit(0);
                }
              : null,
        ),
        FakeCodexProcessHandle(
          onLine: (process, line) {
            final id = (jsonDecode(line) as Map)['id'];
            if (id == 0) {
              process.emitJson({'id': id, 'result': <String, Object?>{}});
            } else if (id == 1) {
              process.emitJson({
                'id': id,
                'result': {
                  'rateLimits': {
                    'limitId': 'codex',
                    'primary': null,
                    'secondary': null,
                  },
                },
              });
            }
          },
          onCloseStdin: (process) => process.exit(0),
        ),
      ]);
      final client = CodexAppServerRateLimitsClient(
        launcher: launcher,
        executableResolver: (executable) => executable,
        timeouts: const CodexAppServerTimeouts(
          version: Duration(milliseconds: 30),
        ),
      );
      final command = CaptureCodexRateLimitsCommand(
        readRateLimits: client.read,
      );

      await command.run(['--database', databasePath]);

      expect(
        launcher.starts.where((start) => start.arguments.single == '--version'),
        hasLength(2),
      );
      final database = sqlite3.open(databasePath);
      addTearDown(database.close);
      final attempt = database.select('''
        SELECT source_version, status, error_category
        FROM account_quota_capture_attempts
      ''').single;
      expect(attempt['source_version'], scenario.sourceVersion);
      expect(attempt['status'], scenario.status);
      expect(attempt['error_category'], scenario.errorCategory);
    });
  }

  test('reports persistence failure without exposing SQLite text', () async {
    final command = CaptureCodexRateLimitsCommand(
      readRateLimits: () async => _completeSnapshot(),
    );

    final result = await command.run(['--database', '/dev/null']);

    expect(result.exitCode, 1);
    expect(result.payload, {'accepted': false, 'error': 'persistence_failed'});
  });
}

CodexRateLimitsSnapshot _completeSnapshot() {
  return CodexRateLimitsSnapshot.parse(
    {
      'rateLimits': {
        'limitId': 'codex',
        'primary': {
          'usedPercent': 12,
          'windowDurationMins': 300,
          'resetsAt': null,
        },
        'secondary': {
          'usedPercent': 12,
          'windowDurationMins': 300,
          'resetsAt': null,
        },
      },
      'rateLimitsByLimitId': {
        'codex': {
          'limitId': 'codex',
          'primary': {
            'usedPercent': 12,
            'windowDurationMins': 300,
            'resetsAt': null,
          },
          'secondary': {
            'usedPercent': 12,
            'windowDurationMins': 300,
            'resetsAt': null,
          },
        },
      },
    },
    observedAt: DateTime.parse('2026-08-27T00:00:00Z'),
    sourceVersion: '0.150.0',
  );
}

CodexRateLimitsSnapshot _emptySnapshot() {
  return CodexRateLimitsSnapshot.parse(
    {
      'rateLimits': {'limitId': 'codex', 'primary': null, 'secondary': null},
      'rateLimitsByLimitId': <String, Object?>{},
    },
    observedAt: DateTime.parse('2026-08-27T00:00:00Z'),
    sourceVersion: '0.150.0',
  );
}
