import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'quota-connector-cli-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test(
    'ingests a Claude status-line fixture into the selected database',
    () async {
      final databasePath = '${temporaryDirectory.path}/quota.sqlite';
      final fixture = await File('test/fixtures/claude_statusline_quota.json')
          .readAsString();

      final result = await _runCli([
        'ingest-claude-statusline',
        '--database',
        databasePath,
        '--observed-at',
        '2026-08-26T01:23:45Z',
      ], fixture);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(jsonDecode(result.stdout), {
        'accepted': true,
        'provider': 'claude',
      });

      final database = sqlite3.open(databasePath);
      addTearDown(database.close);
      final row = database.select('''
      SELECT provider, five_hour_used_percentage, seven_day_used_percentage
      FROM quota_snapshots
    ''').single;
      expect(row['provider'], 'claude');
      expect(row['five_hour_used_percentage'], 72.5);
      expect(row['seven_day_used_percentage'], 43.0);
    },
  );

  test('keeps one Claude observation per capture interval', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';
    final fixture = await File('test/fixtures/claude_statusline_quota.json')
        .readAsString();

    Future<_CliResult> ingestAt(String observedAt) => _runCli([
      'ingest-claude-statusline',
      '--database',
      databasePath,
      '--observed-at',
      observedAt,
    ], fixture);

    expect((await ingestAt('2026-08-26T01:00:00Z')).exitCode, 0);

    final withinInterval = await ingestAt('2026-08-26T01:04:59Z');
    expect(withinInterval.exitCode, 0, reason: withinInterval.stderr);
    expect(jsonDecode(withinInterval.stdout), {
      'accepted': true,
      'provider': 'claude',
      'skipped': true,
    });

    expect((await ingestAt('2026-08-26T01:05:00Z')).exitCode, 0);

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    expect(
      database
          .select('SELECT observed_at_ms FROM quota_snapshots ORDER BY id')
          .map((row) => row['observed_at_ms']),
      [
        DateTime.parse('2026-08-26T01:00:00Z').millisecondsSinceEpoch,
        DateTime.parse('2026-08-26T01:05:00Z').millisecondsSinceEpoch,
      ],
    );
  });

  test('reports malformed JSON without creating a database', () async {
    final databasePath = '${temporaryDirectory.path}/quota.sqlite';

    final result = await _runCli([
      'ingest-claude-statusline',
      '--database',
      databasePath,
    ], '{');

    expect(result.exitCode, 64);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'malformed_json',
    });
    expect(File(databasePath).existsSync(), isFalse);
  });

  test('reports a persistence failure for an unusable SQLite target', () async {
    final fixture = await File('test/fixtures/claude_statusline_quota.json')
        .readAsString();

    final result = await _runCli([
      'ingest-claude-statusline',
      '--database',
      '/dev/null',
    ], fixture);

    expect(result.exitCode, 1);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'persistence_failure',
    });
  });
}

Future<_CliResult> _runCli(List<String> arguments, String standardInput) async {
  final process = await Process.start(Platform.resolvedExecutable, [
    'run',
    'bin/quota_connector.dart',
    ...arguments,
  ], workingDirectory: Directory.current.path);
  process.stdin.write(standardInput);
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
