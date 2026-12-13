import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/installation_secret.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'capture-codex-cli-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('captures fake App Server quota windows through the real CLI', () async {
    final fakeBin = Directory('${temporaryDirectory.path}/bin');
    await fakeBin.create();
    await _writeFakeCodex(fakeBin, version: '0.150.0', result: _validResult());
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';

    final result = await _runCli([
      'capture-codex-rate-limits',
      '--database',
      databasePath,
    ], fakeBin);

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'provider': 'codex',
      'persistedRows': 2,
      'sourceVersion': '0.150.0',
      'captureStatus': 'complete',
    });
    expect(result.stderr, isNot(contains('private fake stderr')));

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT
        provider,
        source_version,
        bucket_key,
        limit_id,
        window_slot,
        window_duration_mins,
        resets_at_ms
      FROM account_quota_window_snapshots
      ORDER BY bucket_key
    ''');
    expect(rows, hasLength(2));
    expect(rows.first['provider'], 'codex');
    expect(rows.first['source_version'], '0.150.0');
    expect(rows.first['bucket_key'], 'codex');
    expect(rows.last['bucket_key'], 'codex_other');
    expect(rows.last['limit_id'], isNull);
    expect(rows.last['window_duration_mins'], isNull);
    expect(rows.last['resets_at_ms'], isNull);
  });

  test('records a complete capture attempt with its quota windows', () async {
    final fakeBin = Directory('${temporaryDirectory.path}/bin');
    await fakeBin.create();
    await _writeFakeCodex(fakeBin, version: '0.150.0', result: _validResult());
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';

    final result = await _runCli([
      'capture-codex-rate-limits',
      '--database',
      databasePath,
    ], fakeBin);

    expect(result.exitCode, 0, reason: result.stderr);

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final tables = database.select('''
      SELECT name
      FROM sqlite_master
      WHERE type = 'table' AND name = 'account_quota_capture_attempts'
    ''');
    expect(tables, hasLength(1));

    final attempts = database.select('''
      SELECT provider, source_version, status, error_category
      FROM account_quota_capture_attempts
    ''');
    expect(attempts, hasLength(1));
    final attempt = attempts.single;
    expect(attempt['provider'], 'codex');
    expect(attempt['source_version'], '0.150.0');
    expect(attempt['status'], 'complete');
    expect(attempt['error_category'], isNull);
    final key = database
        .select(
          'SELECT DISTINCT account_key FROM account_quota_window_snapshots',
        )
        .single['account_key'];
    expect(
      key,
      accountKey(
        loadOrCreateInstallationSecret(database),
        'codex',
        'fake-id',
        'routing-id',
      ),
    );
    expect(
      database
          .select('SELECT account_key FROM account_quota_capture_attempts')
          .single['account_key'],
      key,
    );
  });

  test('records the installed Codex version after a patch update', () async {
    final fakeBin = Directory('${temporaryDirectory.path}/bin');
    await fakeBin.create();
    await _writeFakeCodex(fakeBin, version: '0.150.1', result: _validResult());
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final markerPath = '${temporaryDirectory.path}/app-server-started';

    final result = await _runCli(
      ['capture-codex-rate-limits', '--database', databasePath],
      fakeBin,
      markerPath: markerPath,
    );

    expect(result.exitCode, 0, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': true,
      'provider': 'codex',
      'persistedRows': 2,
      'sourceVersion': '0.150.1',
      'captureStatus': 'complete',
    });
    expect(File(markerPath).existsSync(), isTrue);

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final version = database.select('''
      SELECT source_version
      FROM account_quota_window_snapshots
      LIMIT 1
    ''').single['source_version'];
    expect(version, '0.150.1');
  });

  test(
    'persists a degraded single-bucket fallback after map incompatibility',
    () async {
      final fakeBin = Directory('${temporaryDirectory.path}/bin');
      await fakeBin.create();
      await _writeFakeCodex(
        fakeBin,
        version: '0.150.1',
        result: _mapIncompatibleResult(),
      );
      final databasePath = '${temporaryDirectory.path}/quota.sqlite';

      final result = await _runCli([
        'capture-codex-rate-limits',
        '--database',
        databasePath,
      ], fakeBin);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(jsonDecode(result.stdout), {
        'accepted': true,
        'provider': 'codex',
        'persistedRows': 1,
        'sourceVersion': '0.150.1',
        'captureStatus': 'degraded',
      });

      final database = sqlite3.open(databasePath);
      addTearDown(database.close);
      final attempt = database.select('''
      SELECT status, error_category
      FROM account_quota_capture_attempts
    ''').single;
      expect(attempt['status'], 'degraded');
      expect(attempt['error_category'], 'codex_multi_bucket_contract_invalid');
    },
  );

  test(
    'records a failed capture when the fallback bucket is incompatible',
    () async {
      final fakeBin = Directory('${temporaryDirectory.path}/bin');
      await fakeBin.create();
      await _writeFakeCodex(
        fakeBin,
        version: '0.150.1',
        result: {'rateLimitsByLimitId': <String, Object?>{}},
      );
      final databasePath = '${temporaryDirectory.path}/quota.sqlite';

      final result = await _runCli([
        'capture-codex-rate-limits',
        '--database',
        databasePath,
      ], fakeBin);

      expect(result.exitCode, 1);
      expect(jsonDecode(result.stdout), {
        'accepted': false,
        'error': 'codex_contract_invalid',
      });

      final database = sqlite3.open(databasePath);
      addTearDown(database.close);
      final attempt = database.select('''
      SELECT source_version, status, error_category
      FROM account_quota_capture_attempts
    ''').single;
      expect(attempt['source_version'], '0.150.1');
      expect(attempt['status'], 'failed');
      expect(attempt['error_category'], 'codex_contract_invalid');
      final windows = database.select('''
      SELECT count(*) AS count
      FROM account_quota_window_snapshots
    ''').single['count'];
      expect(windows, 0);
    },
  );
}

Future<void> _writeFakeCodex(
  Directory fakeBin, {
  required String version,
  required Map<String, Object?> result,
}) async {
  final executable = File('${fakeBin.path}/codex');
  final script =
      '''
#!/usr/bin/env node
const fs = require('node:fs');
const readline = require('node:readline');

const args = process.argv.slice(2);
if (args.length === 1 && args[0] === '--version') {
  process.stdout.write('codex-cli $version\\n');
  process.exit(0);
}
if (args.length !== 1 || args[0] !== 'app-server') {
  process.exit(2);
}

if (process.env.APP_SERVER_MARKER) {
  fs.writeFileSync(process.env.APP_SERVER_MARKER, 'started');
}
process.stderr.write('private fake stderr\\n');

const lines = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});
let routing = false;
lines.on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === 0) {
    routing = message.params.capabilities?.experimentalApi;
    process.stdout.write(JSON.stringify({ id: 0, result: {} }) + '\\n');
  } else if (message.method === 'account/read') {
    process.stdout.write(JSON.stringify({id:message.id,result:{userId:'fake-id',workspaceRouting:routing ? {chatgptAccountId:'routing-id'} : null,account:{type:'chatgpt',workspaceName:'private-workspace'}}}) + '\\n');
  } else if (message.id === 1) {
    process.stdout.write(
      JSON.stringify({ id: 1, result: ${jsonEncode(result)} }) + '\\n',
    );
  }
});
''';
  await executable.writeAsString(script);
  final chmod = await Process.run('/bin/chmod', ['+x', executable.path]);
  if (chmod.exitCode != 0) {
    throw StateError('Failed to make the fake Codex executable runnable.');
  }
}

Map<String, Object?> _validResult() {
  return {
    'rateLimits': {
      'limitId': 'codex',
      'primary': {
        'usedPercent': 12,
        'windowDurationMins': 15,
        'resetsAt': 1787792400,
      },
      'secondary': null,
    },
    'rateLimitsByLimitId': {
      'codex': {
        'limitId': 'codex',
        'primary': {
          'usedPercent': 12,
          'windowDurationMins': 15,
          'resetsAt': 1787792400,
        },
        'secondary': null,
      },
      'codex_other': {
        'limitId': null,
        'primary': {
          'usedPercent': 4,
          'windowDurationMins': null,
          'resetsAt': null,
        },
        'secondary': null,
      },
    },
  };
}

Map<String, Object?> _mapIncompatibleResult() {
  return {
    'rateLimits': {
      'limitId': 'codex',
      'primary': {
        'usedPercent': 32,
        'windowDurationMins': 15,
        'resetsAt': 1787792400,
      },
      'secondary': null,
    },
    'rateLimitsByLimitId': {'codex': 'incompatible'},
  };
}

Future<_CliResult> _runCli(
  List<String> arguments,
  Directory fakeBin, {
  String? markerPath,
}) async {
  final originalPath = Platform.environment['PATH'] ?? '';
  final environment = <String, String>{
    ...Platform.environment,
    'PATH': '${fakeBin.path}:$originalPath',
  };
  if (markerPath != null) {
    environment['APP_SERVER_MARKER'] = markerPath;
  }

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
