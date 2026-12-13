import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:quota_connector/src/sqlite_provider_status_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'monitor-provider-status-cli-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test(
    'reports a missing registration without claiming a pending incident',
    () async {
      final databasePath = '${temporaryDirectory.path}/quota.sqlite';
      final registrationPath =
          '${temporaryDirectory.path}/missing-push-registration.json';
      _saveFreshIncident(databasePath);

      final preview = await _runCli([
        'monitor-provider-status',
        '--json',
        '--database',
        databasePath,
        '--registration-file',
        registrationPath,
        '--dry-run',
      ]);
      expect(preview.exitCode, 0, reason: preview.stderr);
      expect(jsonDecode(preview.stdout), {
        'accepted': true,
        'dryRun': true,
        'pendingTransitions': 1,
        'suppressedTransitions': 0,
      });
      expect(preview.stdout, isNot(contains(registrationPath)));

      final result = await _runCli([
        'monitor-provider-status',
        '--json',
        '--database',
        databasePath,
        '--registration-file',
        registrationPath,
      ]);

      const expectedPayload = {
        'accepted': false,
        'pendingTransitions': 1,
        'claimedTransitions': 0,
        'deliveredTransitions': 0,
        'error': 'registration_missing',
      };
      expect(result.stdout.trim(), jsonEncode(expectedPayload));
      expect(jsonDecode(result.stdout), expectedPayload);
      expect(result.exitCode, 1, reason: result.stderr);
      // The Dart SDK can print native asset progress before the CLI starts.
      expect(
        result.stderr,
        matches(RegExp(r'^(?:Running build hooks\.\.\.\s*)*$')),
      );
      expect(result.stdout, isNot(contains(databasePath)));
      expect(result.stdout, isNot(contains(registrationPath)));
      expect(result.stderr, isNot(contains(databasePath)));
      expect(result.stderr, isNot(contains(registrationPath)));

      final database = sqlite3.open(databasePath);
      try {
        expect(
          database
              .select(
                'SELECT COUNT(*) AS count '
                'FROM provider_status_notification_states',
              )
              .single['count'],
          0,
        );
        expect(
          database
              .select(
                'SELECT COUNT(*) AS count '
                'FROM provider_status_push_attempts',
              )
              .single['count'],
          0,
        );
      } finally {
        database.close();
      }
    },
  );
}

void _saveFreshIncident(String databasePath) {
  final store = SqliteProviderStatusStore.open(databasePath);
  try {
    store.savePoll(
      ProviderStatusPoll(
        provider: 'codex',
        observedAt: DateTime.now().toUtc(),
        status: ProviderStatusPollStatus.complete,
        errorCategory: null,
        components: const [
          (name: 'Codex API', status: 'major_outage'),
          (name: 'CLI', status: 'operational'),
        ],
      ),
    );
  } finally {
    store.close();
  }
}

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
