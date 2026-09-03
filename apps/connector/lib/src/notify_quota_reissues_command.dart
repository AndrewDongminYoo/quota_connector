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
  String title,
  String body,
});

/// Announces every quota re-issue that has not been announced before.
///
/// The detection half already ships in [SqliteQuotaResetReader]; this command
/// adds only the memory of what it already said, so a schedule running every
/// five minutes announces each re-issue once rather than on every tick.
final class NotifyQuotaReissuesCommand {
  const NotifyQuotaReissuesCommand({
    this.delivery = const OsascriptNotificationDelivery(),
    DateTime Function()? clock,
  }) : _clock = clock ?? _utcNow;

  final QuotaNotificationDelivery delivery;
  final DateTime Function() _clock;

  Future<NotifyQuotaReissuesCommandResult> run(List<String> arguments) async {
    final InspectOptions options;
    try {
      options = InspectOptions.parse(arguments);
    } on FormatException {
      return const NotifyQuotaReissuesCommandResult.invalidInput();
    }

    try {
      final resets = const SqliteQuotaResetReader().read(options.databasePath);
      return await _announce(options.databasePath, _reissues(resets));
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
  ) async {
    final database = sqlite3.open(databasePath);
    try {
      database.execute('PRAGMA busy_timeout = 100');

      final notifiedAtMs = _clock().toUtc().millisecondsSinceEpoch;

      // An existing table on a database that already holds history would put
      // one banner on screen per historical re-issue, so the first run
      // remembers everything it found and announces none of it.
      //
      // Creating the table and filling it share one transaction, which is what
      // makes the table's existence a sound record of "the backfill finished".
      // As two statements a run could die between them, and the next run would
      // read the empty table as an established one and announce the whole
      // history. Emptiness cannot stand in for that either: a first run that
      // found no re-issues leaves the table empty, and treating that as
      // unfinished would swallow the first real re-issue instead.
      if (!tableExists(database, 'quota_reissue_notifications')) {
        return _backfill(database, reissues, notifiedAtMs);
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

/// Records history without announcing it, in one transaction with the table.
NotifyQuotaReissuesCommandResult _backfill(
  Database database,
  List<_Reissue> reissues,
  int notifiedAtMs,
) {
  database.execute('BEGIN');
  try {
    database.execute('''
      CREATE TABLE quota_reissue_notifications (
        provider TEXT NOT NULL,
        window_key TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        notified_at_ms INTEGER NOT NULL,
        delivered INTEGER NOT NULL CHECK (delivered IN (0, 1)),
        PRIMARY KEY (provider, window_key, observed_at_ms)
      )
    ''');
    var recorded = 0;
    for (final reissue in reissues) {
      if (_claim(database, reissue, notifiedAtMs)) {
        recorded++;
      }
    }
    database.execute('COMMIT');
    return NotifyQuotaReissuesCommandResult.success(
      backfilled: true,
      recorded: recorded,
      delivered: 0,
      failed: 0,
    );
  } on Object {
    database.execute('ROLLBACK');
    rethrow;
  }
}

/// Takes ownership of one re-issue, returning false when it was already taken.
///
/// The primary key is the deduplication, so the insert decides in one
/// statement rather than through a read the next tick could race.
bool _claim(Database database, _Reissue reissue, int notifiedAtMs) {
  database.execute(
    '''
      INSERT OR IGNORE INTO quota_reissue_notifications (
        provider, window_key, observed_at_ms, notified_at_ms, delivered
      ) VALUES (?, ?, ?, ?, 0)
    ''',
    [reissue.provider, reissue.windowKey, reissue.observedAtMs, notifiedAtMs],
  );
  return database.updatedRows > 0;
}

void _markDelivered(Database database, _Reissue reissue) {
  database.execute(
    '''
      UPDATE quota_reissue_notifications
      SET delivered = 1
      WHERE provider = ? AND window_key = ? AND observed_at_ms = ?
    ''',
    [reissue.provider, reissue.windowKey, reissue.observedAtMs],
  );
}

/// Flattens both providers' re-issues into announcement order.
List<_Reissue> _reissues(Map<String, Object?> resets) {
  return [
    ..._provider(resets['claude'], 'claude', _claudeReissue),
    ..._provider(resets['codex'], 'codex', _codexReissue),
  ];
}

Iterable<_Reissue> _provider(
  Object? events,
  String provider,
  _Reissue Function(Map<String, Object?>) convert,
) {
  if (events is! List) {
    return const [];
  }
  return events.cast<Map<String, Object?>>().map(convert);
}

_Reissue _claudeReissue(Map<String, Object?> event) {
  final window = event['window']! as String;
  return (
    provider: 'claude',
    windowKey: window,
    observedAtMs: _observedAtMs(event),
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

  final int exitCode;
  final Map<String, Object?> payload;
}
