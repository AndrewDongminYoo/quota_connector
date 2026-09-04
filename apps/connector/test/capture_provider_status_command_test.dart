import 'dart:io';

import 'package:quota_connector/src/capture_provider_status_command.dart';
import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;
  final now = DateTime.parse('2026-09-04T01:00:00Z');

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'capture-provider-status-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('records both providers and exits 0 when both complete', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async => _complete(provider, now),
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', databasePath]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'providers': {
        'codex': {'status': 'complete', 'error': null},
        'claude': {'status': 'complete', 'error': null},
      },
    });

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT provider FROM provider_status_poll_attempts ORDER BY provider
    ''');
    expect(rows.map((row) => row['provider']), ['claude', 'codex']);
  });

  test('records the other provider when one fails, and exits 1', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async {
        if (provider == 'codex') {
          throw const ProviderStatusFailure('status_feed_http_error');
        }
        return _complete(provider, now);
      },
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', databasePath]);

    expect(result.exitCode, 1);
    expect(result.payload, {
      'accepted': false,
      'providers': {
        'codex': {'status': 'failed', 'error': 'status_feed_http_error'},
        'claude': {'status': 'complete', 'error': null},
      },
    });

    final database = sqlite3.open(databasePath);
    addTearDown(database.close);
    final rows = database.select('''
      SELECT provider, status, error_category, observed_at_ms
      FROM provider_status_poll_attempts ORDER BY provider
    ''');
    expect(rows, hasLength(2));
    expect(rows.last['provider'], 'codex');
    expect(rows.last['status'], 'failed');
    expect(rows.last['error_category'], 'status_feed_http_error');
    expect(rows.last['observed_at_ms'], now.millisecondsSinceEpoch);
  });

  test('exits 1 on a degraded poll', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async => ProviderStatusPoll(
        provider: provider,
        observedAt: now,
        status: ProviderStatusPollStatus.degraded,
        errorCategory: 'watched_component_missing',
        components: const [],
      ),
      clock: () => now,
    );

    final result = await command.run(['--json', '--database', databasePath]);

    expect(result.exitCode, 1);
    expect(result.payload['accepted'], isFalse);
  });

  test('rejects a relative database path before fetching', () async {
    var fetched = false;
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async {
        fetched = true;
        return _complete(provider, now);
      },
      clock: () => now,
    );

    final result = await command.run([
      '--json',
      '--database',
      'relative.sqlite',
    ]);

    expect(result.exitCode, 64);
    expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
    expect(fetched, isFalse);
  });

  test('requires the JSON flag', () async {
    final command = CaptureProviderStatusCommand(
      readStatus: (provider) async => _complete(provider, now),
      clock: () => now,
    );

    final result = await command.run(['--database', databasePath]);

    expect(result.exitCode, 64);
  });
}

ProviderStatusPoll _complete(String provider, DateTime now) {
  return ProviderStatusPoll(
    provider: provider,
    observedAt: now,
    status: ProviderStatusPollStatus.complete,
    errorCategory: null,
    components: [
      for (final name in watchedProviderComponents[provider]!)
        (name: name, status: 'operational'),
    ],
  );
}
