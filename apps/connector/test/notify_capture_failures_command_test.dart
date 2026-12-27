import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/export_state_command.dart';
import 'package:quota_connector/src/inspect_latest_command.dart';
import 'package:quota_connector/src/inspect_resets_command.dart';
import 'package:quota_connector/src/monitor_provider_status_command.dart';
import 'package:quota_connector/src/notify_capture_failures_command.dart';
import 'package:quota_connector/src/notify_quota_reissues_command.dart';
import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:quota_connector/src/quota_notification_delivery.dart';
import 'package:quota_connector/src/sqlite_account_quota_window_store.dart';
import 'package:quota_connector/src/sqlite_provider_status_store.dart';
import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _claims = 'codex_capture_failure_notifications';
const _accountKey = 'account-key-for-test-only';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;
  late _RecordingDelivery delivery;

  setUp(() {
    temporaryDirectory = Directory.systemTemp.createTempSync(
      'notify-capture-failures-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
    delivery = _RecordingDelivery();
  });

  tearDown(() => temporaryDirectory.deleteSync(recursive: true));

  Future<NotifyCaptureFailuresCommandResult> run({
    bool dryRun = false,
    QuotaNotificationDelivery? through,
  }) =>
      NotifyCaptureFailuresCommand(delivery: through ?? delivery)
          .run(['--json', '--database', databasePath, if (dryRun) '--dry-run']);

  test('alerts once at the sixth consecutive failure', () async {
    _fail(databasePath, from: 0, count: 5);
    final below = await run();
    expect(below.exitCode, 0);
    expect(below.payload, _success(failedAttempts: 5));
    expect(delivery.availabilityChecks, 0);
    expect(delivery.messages, isEmpty);
    expect(_claimRows(databasePath), isNull);

    _fail(databasePath, from: 5);
    final sixth = await run();
    expect(sixth.exitCode, 0);
    expect(
      sixth.payload,
      _success(failedAttempts: 6, recorded: 1, delivered: 1),
    );
    expect(delivery.messages, hasLength(1));
    final claim = _claimRows(databasePath)!.single;
    expect(claim['run_started_at_ms'], _time(0).millisecondsSinceEpoch);
    expect(claim['delivered'], 1);

    _fail(databasePath, from: 6, count: 8);
    final later = await run();
    expect(later.payload, _success(failedAttempts: 14));
    expect(delivery.messages, hasLength(1));
    expect(delivery.availabilityChecks, 1);
    expect(_claimRows(databasePath), hasLength(1));
  });

  for (final degraded in [false, true]) {
    final status = degraded ? 'degraded' : 'complete';
    test('a $status attempt ends the run and a later run alerts', () async {
      _fail(databasePath, from: 0, count: 6);
      await run();
      _succeed(databasePath, 6, degraded: degraded);
      final ended = await run();
      expect(ended.payload, _success(failedAttempts: 0));

      _fail(databasePath, from: 7, count: 5);
      final below = await run();
      expect(below.payload, _success(failedAttempts: 5));
      expect(delivery.messages, hasLength(1));

      _fail(databasePath, from: 12);
      final again = await run();
      expect(again.payload['delivered'], 1);
      expect(delivery.messages, hasLength(2));
      expect(_claimRows(databasePath), hasLength(2));
    });
  }

  test('a success in the same millisecond as a failure ends the run', () async {
    _fail(databasePath, from: 0, count: 6);
    _succeed(databasePath, 5);
    final result = await run();
    expect(result.payload, _success(failedAttempts: 0));
    expect(delivery.messages, isEmpty);
  });

  test('the first use ignores ended runs', () async {
    _fail(databasePath, from: 0, count: 10);
    _succeed(databasePath, 10);
    _fail(databasePath, from: 11, count: 2);
    final result = await run();
    expect(result.payload, _success(failedAttempts: 2));
    expect(delivery.messages, isEmpty);
    expect(_claimRows(databasePath), isNull);
  });

  test('the first use announces only the current run', () async {
    _fail(databasePath, from: 0, count: 10);
    _succeed(databasePath, 10);
    _fail(databasePath, from: 11, count: 9);
    final result = await run();
    expect(
      result.payload,
      _success(failedAttempts: 9, recorded: 1, delivered: 1),
    );
    expect(delivery.messages.single.body, contains('9회'));
  });

  test('unavailable delivery leaves the run for the next command', () async {
    _fail(databasePath, from: 0, count: 6);
    delivery.available = false;
    final unavailable = await run();
    expect(unavailable.exitCode, 1);
    expect(unavailable.payload, {
      'accepted': false,
      'error': 'notification_unavailable',
    });
    expect(_claimRows(databasePath), isNull);
    expect(delivery.messages, isEmpty);

    delivery.available = true;
    final result = await run();
    expect(result.payload['delivered'], 1);
    expect(delivery.messages, hasLength(1));
  });

  test('a failed delivery is reported and not retried', () async {
    _fail(databasePath, from: 0, count: 6);
    delivery.accepts = false;
    final failed = await run();
    expect(failed.exitCode, 0);
    expect(failed.payload, _success(failedAttempts: 6, recorded: 1, failed: 1));
    expect(_claimRows(databasePath)!.single['delivered'], 0);

    delivery.accepts = true;
    final repeat = await run();
    expect(repeat.payload, _success(failedAttempts: 6));
    expect(delivery.messages, hasLength(1));
  });

  test('overlapping command runs deliver at most one alert', () async {
    _fail(databasePath, from: 0, count: 6);
    final bothWaiting = Completer<void>();
    delivery.onAvailabilityCheck = () {
      if (delivery.availabilityChecks == 2) bothWaiting.complete();
      return bothWaiting.future;
    };
    final results = await Future.wait([run(), run()]);
    expect(delivery.availabilityChecks, 2);
    expect(results.map((result) => result.exitCode), [0, 0]);
    expect(
      results.map((result) => result.payload['recorded']),
      unorderedEquals([0, 1]),
    );
    expect(delivery.messages, hasLength(1));
    expect(_claimRows(databasePath), hasLength(1));
  });

  test('a run that ends during the availability check is silent', () async {
    _fail(databasePath, from: 0, count: 6);
    delivery.onAvailabilityCheck = () async => _succeed(databasePath, 6);
    final result = await run();
    expect(result.payload, _success(failedAttempts: 0));
    expect(delivery.messages, isEmpty);
    expect(_claimRows(databasePath), isNull);
  });

  test('a missing database fails like the re-issue notifier', () async {
    final reissues = await NotifyQuotaReissuesCommand(delivery: delivery)
        .run(['--json', '--database', databasePath]);
    for (final dryRun in [false, true]) {
      final result = await run(dryRun: dryRun);
      expect(result.exitCode, reissues.exitCode);
      expect(result.payload, reissues.payload);
    }
    expect(File(databasePath).existsSync(), isFalse);
  });

  test('a database without the attempts table has no current run', () async {
    sqlite3.open(databasePath)
      ..execute('CREATE TABLE unrelated (id INTEGER)')
      ..close();
    final result = await run();
    expect(result.exitCode, 0);
    expect(result.payload, _success(failedAttempts: 0));
    final preview = await run(dryRun: true);
    expect(preview.exitCode, 0);
    expect(preview.payload, _preview(failedAttempts: 0, pending: false));
  });

  test('the preview reports a pending alert without writing', () async {
    _fail(databasePath, from: 0, count: 5);
    final below = await run(dryRun: true);
    expect(below.payload, _preview(failedAttempts: 5, pending: false));

    _fail(databasePath, from: 5);
    final before = File(databasePath).readAsBytesSync();
    final pending = await run(dryRun: true);
    expect(pending.exitCode, 0);
    expect(pending.payload, _preview(failedAttempts: 6, pending: true));
    expect(File(databasePath).readAsBytesSync(), before);
    expect(_claimRows(databasePath), isNull);
    expect(delivery.availabilityChecks, 0);
    expect(delivery.messages, isEmpty);

    await run();
    final claimed = await run(dryRun: true);
    expect(claimed.payload, _preview(failedAttempts: 6, pending: false));
  });

  test('rejects invalid arguments', () async {
    for (final arguments in [
      ['--database', databasePath],
      ['--json', '--database', 'relative'],
      ['--json', '--database', databasePath, '--dry-run', '--dry-run'],
      ['--json', '--database', '--dry-run'],
    ]) {
      final result = await NotifyCaptureFailuresCommand(delivery: delivery)
          .run(arguments);
      expect(result.exitCode, 64);
      expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
    }
    expect(File(databasePath).existsSync(), isFalse);
  });

  test('the alert explains the latest known error in Korean', () async {
    _fail(databasePath, from: 0, count: 5);
    _fail(databasePath, from: 5, category: 'codex_not_found');
    await run();
    final message = delivery.messages.single;
    expect(message.title, 'Codex 사용량 수집 실패');
    expect(message.body, '6회 연속으로 수집하지 못했습니다. 최근 원인: Codex CLI를 찾을 수 없습니다.');
  });

  test('every category that a capture can store has its own words', () async {
    final source = File('lib/src/codex_app_server_rate_limits_client.dart')
        .readAsStringSync();
    final categories = RegExp(r"'((?:app_server|codex)_\w+)'")
        .allMatches(source)
        .map((match) => match.group(1)!)
        .toSet();
    expect(categories, contains('app_server_rate_limits_read_failed'));
    // The client swallows this failure, so no attempt stores it.
    categories.remove('app_server_account_read_failed');

    final bodies = <String>{};
    for (final category in {...categories, 'unknown_category'}) {
      databasePath = '${temporaryDirectory.path}/$category.sqlite';
      _fail(databasePath, from: 0, count: 6, category: category);
      await run();
      final body = delivery.messages.last.body;
      expect(body, isNot(contains(category)));
      bodies.add(body);
    }
    expect(bodies, hasLength(categories.length + 1));
  });

  test('the alert and output expose no private or raw value', () async {
    const raw = 'GET https://example.test/raw failed in /Users/someone';
    _succeed(databasePath, 0);
    _fail(databasePath, from: 1, count: 6, category: raw);
    final preview = await run(dryRun: true);
    final result = await run();
    final visible = jsonEncode([
      preview.payload,
      result.payload,
      for (final message in delivery.messages) [message.title, message.body],
    ]);
    expect(delivery.messages, hasLength(1));
    for (final private in [raw, 'example.test', '/', _accountKey]) {
      expect(visible, isNot(contains(private)));
    }
  });

  test('existing commands accept a database with the claim table', () async {
    _succeed(databasePath, 0);
    _fail(databasePath, from: 1, count: 6);
    await run();
    expect(_claimRows(databasePath), hasLength(1));

    final arguments = ['--json', '--database', databasePath];
    expect(const InspectLatestCommand().run(arguments).exitCode, 0);
    expect(const InspectResetsCommand().run(arguments).exitCode, 0);
    final exported = const ExportStateCommand().run([
      ...arguments,
      '--output',
      '${temporaryDirectory.path}/state.json',
    ]);
    expect(exported.exitCode, 0);
    final reissues = await NotifyQuotaReissuesCommand(delivery: delivery)
        .run(arguments);
    expect(reissues.exitCode, 0);
    _succeed(databasePath, 7);
    expect(delivery.messages, hasLength(1));
  });

  test('local failures create no provider outage transition', () async {
    _fail(databasePath, from: 0, count: 6);
    await run();
    final status = SqliteProviderStatusStore.open(databasePath);
    try {
      status.savePoll(
        ProviderStatusPoll(
          provider: 'codex',
          observedAt: _time(5),
          status: ProviderStatusPollStatus.complete,
          errorCategory: null,
          components: const [
            (name: 'Codex API', status: 'operational'),
            (name: 'CLI', status: 'operational'),
          ],
        ),
      );
    } finally {
      status.close();
    }
    final monitor = await MonitorProviderStatusCommand(clock: () => _time(5))
        .run([
          '--json',
          '--database',
          databasePath,
          '--registration-file',
          '${temporaryDirectory.path}/missing-registration.json',
        ]);
    expect(monitor.exitCode, 0);
    expect(monitor.payload['pendingTransitions'], 0);
  });
}

Map<String, Object?> _success({
  required int failedAttempts,
  int recorded = 0,
  int delivered = 0,
  int failed = 0,
}) => {
  'accepted': true,
  'failedAttempts': failedAttempts,
  'recorded': recorded,
  'delivered': delivered,
  'failed': failed,
};

Map<String, Object?> _preview({
  required int failedAttempts,
  required bool pending,
}) => {
  'accepted': true,
  'dryRun': true,
  'failedAttempts': failedAttempts,
  'alertPending': pending,
};

DateTime _time(int attempt) =>
    DateTime.utc(2026, 12, 27, 8).add(Duration(minutes: 5 * attempt));

void _fail(
  String databasePath, {
  required int from,
  int count = 1,
  String category = 'app_server_rate_limits_read_failed',
}) {
  final store = SqliteAccountQuotaWindowStore.open(databasePath);
  try {
    for (var attempt = from; attempt < from + count; attempt++) {
      store.saveFailure(
        observedAt: _time(attempt),
        sourceVersion: null,
        errorCategory: category,
      );
    }
  } finally {
    store.close();
  }
}

void _succeed(String databasePath, int attempt, {bool degraded = false}) {
  final bucket = {
    'limitId': 'codex',
    'primary': {
      'usedPercent': 20,
      'windowDurationMins': 10080,
      'resetsAt': 1800000000,
    },
  };
  final snapshot = CodexRateLimitsSnapshot.parse(
    {
      'rateLimits': bucket,
      'rateLimitsByLimitId': degraded ? 'invalid' : {'codex': bucket},
    },
    observedAt: _time(attempt),
    sourceVersion: 'test',
  );
  expect(snapshot.captureStatus.name, degraded ? 'degraded' : 'complete');
  final store = SqliteAccountQuotaWindowStore.open(databasePath);
  try {
    store.saveSnapshot(snapshot, account: _accountKey);
  } finally {
    store.close();
  }
}

/// Returns null while the claim table does not exist.
ResultSet? _claimRows(String databasePath) {
  final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
  try {
    final exists = database.select(
      'SELECT 1 FROM sqlite_master WHERE name = ?',
      [_claims],
    ).isNotEmpty;
    return exists ? database.select('SELECT * FROM $_claims') : null;
  } finally {
    database.close();
  }
}

final class _RecordingDelivery implements QuotaNotificationDelivery {
  final List<({String title, String body})> messages = [];
  var accepts = true;
  var available = true;
  var availabilityChecks = 0;
  Future<void> Function()? onAvailabilityCheck;

  @override
  Future<bool> isAvailable() async {
    availabilityChecks++;
    await onAvailabilityCheck?.call();
    return available;
  }

  @override
  Future<bool> deliver({required String title, required String body}) async {
    messages.add((title: title, body: body));
    return accepts;
  }
}
