import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'inspect_options.dart';
import 'quota_notification_delivery.dart';
import 'sqlite_quota_reset_reader.dart';
import 'sqlite_table_support.dart';

/// One re-issue that has been turned into notification text.
typedef _Reissue = ({
  String provider,
  String windowKey,
  int observedAtMs,
  String accountKey,
  String title,
  String body,
});

// Legacy rows cannot identify the account that was notified.
const _legacyAccount = '*';
const _unassignedAccount = '';
const _notificationsTable = 'quota_reissue_notifications';

/// Announces every quota re-issue that has not been announced before.
///
/// The detection half already ships in [SqliteQuotaResetReader]; this command
/// adds only the memory of what it already said, so a schedule running every
/// five minutes announces each re-issue once rather than on every tick.
final class NotifyQuotaReissuesCommand {
  const NotifyQuotaReissuesCommand({
    this.delivery = const QuotaBarNotificationDelivery(),
    DateTime Function()? clock,
  }) : _clock = clock ?? _utcNow;

  final QuotaNotificationDelivery delivery;
  final DateTime Function() _clock;

  Future<NotifyQuotaReissuesCommandResult> run(List<String> arguments) async {
    final InspectOptions options;
    final parsedArguments = [...arguments];
    final dryRunIndex = parsedArguments.indexOf('--dry-run');
    final dryRun = dryRunIndex >= 0;
    if (dryRun) {
      if (dryRunIndex > 0 && parsedArguments[dryRunIndex - 1] == '--database') {
        return const NotifyQuotaReissuesCommandResult.invalidInput();
      }
      parsedArguments.removeAt(dryRunIndex);
    }
    try {
      options = InspectOptions.parse(parsedArguments);
    } on FormatException {
      return const NotifyQuotaReissuesCommandResult.invalidInput();
    }

    try {
      final now = _clock().toUtc();
      final resets = const SqliteQuotaResetReader().read(
        options.databasePath,
        now: now,
      );
      final reissues = _reissues(resets);
      if (dryRun) {
        return _preview(options.databasePath, reissues);
      }
      return await _announce(
        options.databasePath,
        reissues,
        now.millisecondsSinceEpoch,
      );
    } on FormatException {
      return const NotifyQuotaReissuesCommandResult.notificationFailure();
    } on FileSystemException {
      return const NotifyQuotaReissuesCommandResult.notificationFailure();
    } on SqliteException {
      return const NotifyQuotaReissuesCommandResult.notificationFailure();
    }
  }

  Future<NotifyQuotaReissuesCommandResult> _announce(
    String databasePath,
    List<_Reissue> reissues,
    int notifiedAtMs,
  ) async {
    final database = sqlite3.open(databasePath);
    try {
      database.execute('PRAGMA busy_timeout = 100');

      final backfilled = _prepareNotifications(
        database,
        reissues,
        notifiedAtMs,
      );
      if (backfilled != null) {
        return NotifyQuotaReissuesCommandResult.success(
          backfilled: true,
          recorded: backfilled,
          delivered: 0,
          failed: 0,
        );
      }

      if (reissues.any(
            (event) =>
                !_hasClaim(database, _claimKey(event), hasAccounts: true),
          ) &&
          !await delivery.isAvailable()) {
        return const NotifyQuotaReissuesCommandResult.notificationUnavailable();
      }

      var recorded = 0;
      var delivered = 0;
      var failed = 0;

      for (final reissue in reissues) {
        if (!_claim(database, reissue, notifiedAtMs)) {
          continue;
        }
        recorded++;
        // The row is already written, and a failed delivery does not remove
        // it. At-most-once is the right guarantee here, because a notifier
        // that retries every five minutes is worse than one that misses an
        // event.
        if (await delivery.deliver(title: reissue.title, body: reissue.body)) {
          _markDelivered(database, reissue);
          delivered++;
        } else {
          failed++;
        }
      }

      return NotifyQuotaReissuesCommandResult.success(
        backfilled: false,
        recorded: recorded,
        delivered: delivered,
        failed: failed,
      );
    } finally {
      database.close();
    }
  }
}

NotifyQuotaReissuesCommandResult _preview(
  String databasePath,
  List<_Reissue> reissues,
) {
  final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
  try {
    database.execute('PRAGMA busy_timeout = 100');
    database.execute('BEGIN');
    final keys = reissues.map(_claimKey).toSet();
    if (!tableExists(database, _notificationsTable)) {
      return NotifyQuotaReissuesCommandResult.preview(
        pending: 0,
        suppressed: keys.length,
      );
    }
    final hasAccounts = hasAccountKey(database, _notificationsTable);
    final pending = keys
        .where((key) => !_hasClaim(database, key, hasAccounts: hasAccounts))
        .length;
    return NotifyQuotaReissuesCommandResult.preview(
      pending: pending,
      suppressed: 0,
    );
  } finally {
    database.close();
  }
}

(String, String, int, String) _claimKey(_Reissue reissue) => (
  reissue.provider,
  reissue.windowKey,
  reissue.observedAtMs,
  reissue.accountKey,
);

bool _hasClaim(
  Database database,
  (String, String, int, String) key, {
  required bool hasAccounts,
}) {
  return database
      .select(
        '''
      SELECT 1 FROM $_notificationsTable
      WHERE provider = ? AND window_key = ? AND observed_at_ms = ?
      ${hasAccounts ? 'AND account_key IN (?, ?)' : ''}
    ''',
        [
          key.$1,
          key.$2,
          key.$3,
          if (hasAccounts) ...[key.$4, _legacyAccount],
        ],
      )
      .isNotEmpty;
}

/// Migrates existing claims, or records historical events on the first run.
///
/// The table and its seed rows commit together even when the history is empty.
/// A legacy claim without an account suppresses the entire timestamp and window,
/// since assigning the claim to any current account could replay an alert.
int? _prepareNotifications(
  Database database,
  List<_Reissue> reissues,
  int notifiedAtMs,
) {
  database.execute('BEGIN IMMEDIATE');
  try {
    int? backfilled;
    if (!tableExists(database, _notificationsTable)) {
      _createNotificationsTable(database);
      var recorded = 0;
      for (final reissue in reissues) {
        if (_claim(database, reissue, notifiedAtMs)) {
          recorded++;
        }
      }
      backfilled = recorded;
    } else if (!hasAccountKey(database, _notificationsTable)) {
      const previousTable = '${_notificationsTable}_legacy';
      database.execute(
        'ALTER TABLE $_notificationsTable RENAME TO $previousTable',
      );
      _createNotificationsTable(database);
      database.execute(
        '''
        INSERT INTO $_notificationsTable (
          provider, window_key, observed_at_ms, account_key, notified_at_ms, delivered
        )
        SELECT provider, window_key, observed_at_ms, ?, notified_at_ms, delivered
        FROM $previousTable
      ''',
        [_legacyAccount],
      );
      database.execute('DROP TABLE $previousTable');
    }
    database.execute('COMMIT');
    return backfilled;
  } on Object {
    database.execute('ROLLBACK');
    rethrow;
  }
}

void _createNotificationsTable(Database database) {
  database.execute('''
    CREATE TABLE $_notificationsTable (
      provider TEXT NOT NULL,
      window_key TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      account_key TEXT NOT NULL,
      notified_at_ms INTEGER NOT NULL,
      delivered INTEGER NOT NULL CHECK (delivered IN (0, 1)),
      PRIMARY KEY (provider, window_key, observed_at_ms, account_key)
    )
  ''');
}

/// Takes ownership of one re-issue, returning false when it was already taken.
///
/// The primary key is the deduplication, so the insert decides in one
/// statement rather than through a read the next tick could race.
bool _claim(Database database, _Reissue reissue, int notifiedAtMs) {
  database.execute(
    '''
      INSERT OR IGNORE INTO $_notificationsTable (
        provider, window_key, observed_at_ms, account_key, notified_at_ms, delivered
      )
      SELECT ?, ?, ?, ?, ?, 0
      WHERE NOT EXISTS (
        SELECT 1 FROM $_notificationsTable
        WHERE provider = ? AND window_key = ? AND observed_at_ms = ? AND account_key = ?
      )
    ''',
    [
      reissue.provider,
      reissue.windowKey,
      reissue.observedAtMs,
      reissue.accountKey,
      notifiedAtMs,
      reissue.provider,
      reissue.windowKey,
      reissue.observedAtMs,
      _legacyAccount,
    ],
  );
  return database.updatedRows > 0;
}

void _markDelivered(Database database, _Reissue reissue) {
  database.execute(
    '''
      UPDATE $_notificationsTable
      SET delivered = 1
      WHERE provider = ? AND window_key = ? AND observed_at_ms = ? AND account_key = ?
    ''',
    [
      reissue.provider,
      reissue.windowKey,
      reissue.observedAtMs,
      reissue.accountKey,
    ],
  );
}

/// Flattens provider transitions into announcement order.
List<_Reissue> _reissues(Map<String, Object?> resets) {
  return [
    ..._provider(resets['claude'], _claudeReissue),
    ..._provider(resets['codex'], _codexReissue),
    ..._provider(resets['antigravity'], _antigravityTransition),
  ];
}

Iterable<_Reissue> _provider(
  Object? events,
  _Reissue Function(Map<String, Object?>) convert,
) {
  if (events is! List) {
    return const [];
  }
  return events.cast<Map<String, Object?>>().map(convert);
}

_Reissue _antigravityTransition(Map<String, Object?> event) {
  final window = event['window']! as String;
  final label = window == 'gemini:fiveHour' ? 'five-hour' : 'weekly';
  final kind = event['kind']! as String;
  return (
    provider: 'antigravity',
    windowKey: window,
    observedAtMs: _observedAtMs(event),
    accountKey: _unassignedAccount,
    title: 'Antigravity quota $kind',
    body: 'Gemini $label quota $kind.',
  );
}

_Reissue _claudeReissue(Map<String, Object?> event) {
  final window = event['window']! as String;
  return (
    provider: 'claude',
    windowKey: window,
    observedAtMs: _observedAtMs(event),
    accountKey: event['accountKey'] as String? ?? _unassignedAccount,
    title: 'Claude quota re-issued',
    body: '$window ${_movement(event)}${_earlySuffix(event)}',
  );
}

_Reissue _codexReissue(Map<String, Object?> event) {
  final bucket = event['bucketKey']! as String;
  final slot = event['windowSlot']! as String;
  return (
    provider: 'codex',
    windowKey: '$bucket:$slot',
    observedAtMs: _observedAtMs(event),
    accountKey: event['accountKey'] as String? ?? _unassignedAccount,
    title: 'Codex quota re-issued',
    body: '$bucket $slot ${_movement(event)}${_earlySuffix(event)}',
  );
}

String _movement(Map<String, Object?> event) {
  final before = _percent(event['previousUsedPercent']);
  final after = _percent(event['usedPercent']);
  return 'went from $before to $after.';
}

/// Whether the quota came back before the boundary the provider advertised.
String _earlySuffix(Map<String, Object?> event) {
  return event['early'] == true
      ? ' It arrived before the predicted reset.'
      : '';
}

/// Renders a stored percentage the way the provider reports it.
///
/// A SQLite real carries float noise that would reach the screen unrounded:
/// the live database holds `56.00000000000001` for one real Claude re-issue.
/// The providers report at most one decimal place, so rounding there loses
/// nothing, and a trailing `.0` is dropped.
String _percent(Object? value) {
  final rounded = ((value! as num).toDouble() * 10).round() / 10;
  final text = rounded == rounded.roundToDouble()
      ? rounded.round().toString()
      : rounded.toStringAsFixed(1);
  return '$text%';
}

int _observedAtMs(Map<String, Object?> event) {
  return DateTime.parse(event['observedAt']! as String).millisecondsSinceEpoch;
}

DateTime _utcNow() => DateTime.now().toUtc();

final class NotifyQuotaReissuesCommandResult {
  const NotifyQuotaReissuesCommandResult._(this.exitCode, this.payload);

  NotifyQuotaReissuesCommandResult.preview({
    required int pending,
    required int suppressed,
  }) : this._(0, {
         'accepted': true,
         'dryRun': true,
         'pendingTransitions': pending,
         'suppressedTransitions': suppressed,
       });

  NotifyQuotaReissuesCommandResult.success({
    required bool backfilled,
    required int recorded,
    required int delivered,
    required int failed,
  }) : this._(0, {
         'accepted': true,
         'backfilled': backfilled,
         'recorded': recorded,
         'delivered': delivered,
         'failed': failed,
       });

  const NotifyQuotaReissuesCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const NotifyQuotaReissuesCommandResult.notificationFailure()
    : this._(1, const {'accepted': false, 'error': 'notification_failed'});

  const NotifyQuotaReissuesCommandResult.notificationUnavailable()
    : this._(1, const {'accepted': false, 'error': 'notification_unavailable'});

  final int exitCode;
  final Map<String, Object?> payload;
}
