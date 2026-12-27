import 'package:sqlite3/sqlite3.dart';

import 'inspect_options.dart';
import 'quota_notification_delivery.dart';
import 'sqlite_table_support.dart';

/// The consecutive failed captures since the latest capture that returned
/// quota.
typedef _FailureRun = ({int attempts, String? latestCategory, int startedAtMs});

const _alertThreshold = 6;
const _attemptsTable = 'account_quota_capture_attempts';
const _notificationsTable = 'codex_capture_failure_notifications';

/// Announces the current run of failed Codex captures once.
///
/// The command never looks at a run that has ended, so the first use on stored
/// history needs no backfill.
final class NotifyCaptureFailuresCommand {
  const NotifyCaptureFailuresCommand({
    this.delivery = const QuotaBarNotificationDelivery(),
  });

  final QuotaNotificationDelivery delivery;

  Future<NotifyCaptureFailuresCommandResult> run(List<String> arguments) async {
    final InspectOptions options;
    final dryRun = arguments.contains('--dry-run');
    try {
      options = InspectOptions.parse([...arguments]..remove('--dry-run'));
    } on FormatException {
      return const NotifyCaptureFailuresCommandResult.invalidInput();
    }

    try {
      // Neither mode creates a missing database.
      final database = sqlite3.open(
        options.databasePath,
        mode: dryRun ? OpenMode.readOnly : OpenMode.readWrite,
      );
      try {
        database.execute('PRAGMA busy_timeout = 100');
        final run = _currentRun(database);
        final pending = _isPending(database, run);
        if (dryRun) {
          return NotifyCaptureFailuresCommandResult.preview(
            failedAttempts: run?.attempts ?? 0,
            pending: pending,
          );
        }
        if (!pending) {
          return NotifyCaptureFailuresCommandResult.success(
            failedAttempts: run?.attempts ?? 0,
          );
        }
        return await _announce(database);
      } finally {
        database.close();
      }
    } on SqliteException {
      return const NotifyCaptureFailuresCommandResult.notificationFailure();
    }
  }

  Future<NotifyCaptureFailuresCommandResult> _announce(
    Database database,
  ) async {
    // No transaction is open here, because a capture waits only briefly for
    // the write lock and this check can take seconds.
    if (!await delivery.isAvailable()) {
      return const NotifyCaptureFailuresCommandResult.notificationUnavailable();
    }

    final (:run, :claimed) = _claim(database);
    if (run == null || !claimed) {
      return NotifyCaptureFailuresCommandResult.success(
        failedAttempts: run?.attempts ?? 0,
      );
    }
    // The claim stays when delivery fails, so a run is announced at most once.
    final delivered = await delivery.deliver(
      title: 'Codex 사용량 수집 실패',
      body:
          '${run.attempts}회 연속으로 수집하지 못했습니다. '
          '최근 원인: ${_cause(run.latestCategory)}',
    );
    if (delivered) {
      database.execute(
        'UPDATE $_notificationsTable SET delivered = 1 '
        'WHERE run_started_at_ms = ?',
        [run.startedAtMs],
      );
    }
    return NotifyCaptureFailuresCommandResult.success(
      failedAttempts: run.attempts,
      recorded: 1,
      delivered: delivered ? 1 : 0,
      failed: delivered ? 0 : 1,
    );
  }
}

/// Reads the run again and claims it under one write lock.
///
/// A capture or another notifier can change the state during the availability
/// check, so the earlier read does not decide.
({_FailureRun? run, bool claimed}) _claim(Database database) {
  database.execute('BEGIN IMMEDIATE');
  try {
    final run = _currentRun(database);
    final pending = _isPending(database, run);
    if (run != null && pending) {
      database.execute('''
        CREATE TABLE IF NOT EXISTS $_notificationsTable (
          run_started_at_ms INTEGER PRIMARY KEY,
          notified_at_ms INTEGER NOT NULL,
          delivered INTEGER NOT NULL CHECK (delivered IN (0, 1))
        )
      ''');
      database.execute('INSERT INTO $_notificationsTable VALUES (?, ?, 0)', [
        run.startedAtMs,
        DateTime.now().millisecondsSinceEpoch,
      ]);
    }
    database.execute('COMMIT');
    return (run: run, claimed: pending);
  } on Object {
    database.execute('ROLLBACK');
    rethrow;
  }
}

/// Returns null when the latest attempt did not fail or none is stored.
///
/// The strict comparison lets a success that shares a timestamp with a failure
/// end the run.
_FailureRun? _currentRun(Database database) {
  if (!tableExists(database, _attemptsTable)) {
    return null;
  }
  final rows = database.select('''
    SELECT observed_at_ms, error_category
    FROM $_attemptsTable
    WHERE provider = 'codex' AND status = 'failed'
      AND observed_at_ms > COALESCE(
        (
          SELECT MAX(observed_at_ms) FROM $_attemptsTable
          WHERE provider = 'codex' AND status <> 'failed'
        ),
        -1
      )
    ORDER BY observed_at_ms
  ''');
  if (rows.isEmpty) {
    return null;
  }
  return (
    attempts: rows.length,
    latestCategory: rows.last['error_category'] as String?,
    startedAtMs: rows.first['observed_at_ms'] as int,
  );
}

bool _isPending(Database database, _FailureRun? run) {
  if (run == null || run.attempts < _alertThreshold) {
    return false;
  }
  return !tableExists(database, _notificationsTable) ||
      database.select(
        'SELECT 1 FROM $_notificationsTable WHERE run_started_at_ms = ?',
        [run.startedAtMs],
      ).isEmpty;
}

/// Describes a stored category without repeating it, so that an unexpected
/// value never reaches the screen.
String _cause(String? category) => switch (category) {
  'app_server_initialize_failed' => 'Codex 앱 서버 초기화에 실패했습니다.',
  'app_server_protocol_invalid' => 'Codex 앱 서버의 응답을 해석할 수 없습니다.',
  'app_server_rate_limits_read_failed' => 'Codex에서 사용량을 조회하지 못했습니다.',
  'app_server_shutdown_failed' => 'Codex 앱 서버가 정상적으로 종료되지 않았습니다.',
  'app_server_start_failed' => 'Codex 앱 서버를 시작하지 못했습니다.',
  'codex_contract_invalid' => 'Codex 사용량 데이터의 형식이 예상과 다릅니다.',
  'codex_not_found' => 'Codex CLI를 찾을 수 없습니다.',
  'codex_version_failed' => 'Codex CLI 버전을 확인하지 못했습니다.',
  'codex_version_timed_out' => 'Codex CLI 버전 확인 시간이 초과되었습니다.',
  _ => '알 수 없는 오류가 발생했습니다.',
};

final class NotifyCaptureFailuresCommandResult {
  const NotifyCaptureFailuresCommandResult._(this.exitCode, this.payload);

  NotifyCaptureFailuresCommandResult.preview({
    required int failedAttempts,
    required bool pending,
  }) : this._(0, {
         'accepted': true,
         'dryRun': true,
         'failedAttempts': failedAttempts,
         'alertPending': pending,
       });

  NotifyCaptureFailuresCommandResult.success({
    required int failedAttempts,
    int recorded = 0,
    int delivered = 0,
    int failed = 0,
  }) : this._(0, {
         'accepted': true,
         'failedAttempts': failedAttempts,
         'recorded': recorded,
         'delivered': delivered,
         'failed': failed,
       });

  const NotifyCaptureFailuresCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const NotifyCaptureFailuresCommandResult.notificationFailure()
    : this._(1, const {'accepted': false, 'error': 'notification_failed'});

  const NotifyCaptureFailuresCommandResult.notificationUnavailable()
    : this._(1, const {'accepted': false, 'error': 'notification_unavailable'});

  final int exitCode;
  final Map<String, Object?> payload;
}
