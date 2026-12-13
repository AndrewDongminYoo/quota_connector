import 'package:sqlite3/sqlite3.dart';

import 'sqlite_table_support.dart';

final class SqliteLatestQuotaReader {
  const SqliteLatestQuotaReader();

  Map<String, Object?> read(String databasePath) {
    final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    try {
      database.execute('PRAGMA busy_timeout = 100');
      final hasCodexSnapshots = tableExists(
        database,
        'account_quota_window_snapshots',
      );
      final hasCodexCaptureAttempts = tableExists(
        database,
        'account_quota_capture_attempts',
      );
      return {
        'claude': tableExists(database, 'quota_snapshots')
            ? _readClaude(database)
            : null,
        'codex': hasCodexSnapshots || hasCodexCaptureAttempts
            ? _readCodex(
                database,
                hasSnapshotTable: hasCodexSnapshots,
                hasCaptureAttemptTable: hasCodexCaptureAttempts,
              )
            : null,
      };
    } finally {
      database.close();
    }
  }
}

Map<String, Object?>? _readClaude(Database database) {
  final rows = database.select('''
    SELECT
      observed_at_ms,
      five_hour_used_percentage,
      five_hour_resets_at_ms,
      seven_day_used_percentage,
      seven_day_resets_at_ms
    FROM quota_snapshots
    WHERE provider = 'claude'
    ORDER BY observed_at_ms DESC, id DESC
    LIMIT 1
  ''');
  if (rows.isEmpty) {
    return null;
  }

  final row = rows.single;
  return {
    'observedAt': _requiredTimestamp(row['observed_at_ms']),
    'fiveHour': _claudeWindow(
      row['five_hour_used_percentage'],
      row['five_hour_resets_at_ms'],
    ),
    'sevenDay': _claudeWindow(
      row['seven_day_used_percentage'],
      row['seven_day_resets_at_ms'],
    ),
  };
}

Map<String, Object?>? _readCodex(
  Database database, {
  required bool hasSnapshotTable,
  required bool hasCaptureAttemptTable,
}) {
  // Resolve ties to one account before loading that capture's windows.
  if (hasCaptureAttemptTable) {
    final account = accountColumn(database, 'account_quota_capture_attempts');
    final captureRows = database.select('''
      SELECT observed_at_ms, source_version, status, error_category,
        $account AS account_key
      FROM account_quota_capture_attempts
      WHERE provider = 'codex'
      ORDER BY observed_at_ms DESC, account_key COLLATE BINARY DESC
      LIMIT 1
    ''');
    if (captureRows.isNotEmpty) {
      final capture = captureRows.single;
      final observedAtMs = _requiredInt(capture['observed_at_ms']);
      final status = _requiredCodexCaptureStatus(capture['status']);
      final error = _nullableString(capture['error_category']);
      if ((status == 'complete') != (error == null)) {
        throw const FormatException('Stored capture status is inconsistent.');
      }
      return {
        'observedAt': _requiredTimestamp(observedAtMs),
        'capture': {
          'status': status,
          'sourceVersion': _nullableString(capture['source_version']),
          'error': error,
        },
        'windows': status == 'failed'
            ? null
            : hasSnapshotTable
            ? _readCodexWindows(database, observedAtMs, capture['account_key'])
            : <Map<String, Object?>>[],
      };
    }
  }

  if (!hasSnapshotTable) {
    return null;
  }

  final account = accountColumn(database, 'account_quota_window_snapshots');
  final rows = database.select('''
    SELECT observed_at_ms, $account AS account_key
    FROM account_quota_window_snapshots
    WHERE provider = 'codex'
    ORDER BY observed_at_ms DESC, account_key COLLATE BINARY DESC
    LIMIT 1
  ''');
  if (rows.isEmpty) {
    return null;
  }
  final latest = rows.single;
  final latestObservedAtMs = _requiredInt(latest['observed_at_ms']);

  return {
    'observedAt': _requiredTimestamp(latestObservedAtMs),
    'windows': _readCodexWindows(
      database,
      latestObservedAtMs,
      latest['account_key'],
    ),
  };
}

List<Map<String, Object?>> _readCodexWindows(
  Database database,
  int observedAtMs,
  Object? account,
) {
  final column = accountColumn(database, 'account_quota_window_snapshots');
  final rows = database.select(
    '''
    SELECT
      source_version,
      bucket_key,
      limit_id,
      limit_name,
      window_slot,
      used_percent,
      window_duration_mins,
      resets_at_ms
    FROM account_quota_window_snapshots
    WHERE provider = 'codex' AND observed_at_ms = ? AND $column IS ?
    ORDER BY
      bucket_key COLLATE BINARY,
      CASE window_slot
        WHEN 'primary' THEN 0
        WHEN 'secondary' THEN 1
        ELSE 2
      END,
      window_slot COLLATE BINARY
  ''',
    [observedAtMs, account],
  );
  return [
    for (final row in rows)
      {
        'sourceVersion': _nullableString(row['source_version']),
        'bucketKey': _requiredString(row['bucket_key']),
        'limitId': _nullableString(row['limit_id']),
        'limitName': _nullableString(row['limit_name']),
        'windowSlot': _requiredString(row['window_slot']),
        'usedPercent': _requiredDouble(row['used_percent']),
        'windowDurationMins': _nullableInt(row['window_duration_mins']),
        'resetsAt': _nullableTimestamp(row['resets_at_ms']),
      },
  ];
}

Map<String, Object?>? _claudeWindow(Object? usedPercent, Object? resetsAtMs) {
  if (usedPercent == null && resetsAtMs == null) {
    return null;
  }
  return {
    'usedPercent': usedPercent == null ? null : _requiredDouble(usedPercent),
    'resetsAt': _nullableTimestamp(resetsAtMs),
  };
}

String _requiredTimestamp(Object? value) {
  final milliseconds = _requiredInt(value);
  try {
    return DateTime.fromMillisecondsSinceEpoch(
      milliseconds,
      isUtc: true,
    ).toIso8601String();
  } on RangeError {
    throw const FormatException('Stored timestamp is out of range.');
  }
}

String? _nullableTimestamp(Object? value) {
  if (value == null) {
    return null;
  }
  return _requiredTimestamp(value);
}

String _requiredString(Object? value) {
  if (value is String) {
    return value;
  }
  throw const FormatException('Expected a stored string.');
}

String? _nullableString(Object? value) {
  if (value == null) {
    return null;
  }
  return _requiredString(value);
}

int _requiredInt(Object? value) {
  if (value is int) {
    return value;
  }
  throw const FormatException('Expected a stored integer.');
}

int? _nullableInt(Object? value) {
  if (value == null) {
    return null;
  }
  return _requiredInt(value);
}

double _requiredDouble(Object? value) {
  if (value is num && value.isFinite) {
    return value.toDouble();
  }
  throw const FormatException('Expected a stored finite number.');
}

String _requiredCodexCaptureStatus(Object? value) {
  final status = _requiredString(value);
  if (!const {'complete', 'degraded', 'failed'}.contains(status)) {
    throw const FormatException('Stored capture status is invalid.');
  }
  return status;
}
