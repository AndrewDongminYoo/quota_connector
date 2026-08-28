import 'package:sqlite3/sqlite3.dart';

final class SqliteLatestQuotaReader {
  const SqliteLatestQuotaReader();

  Map<String, Object?> read(String databasePath) {
    final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    try {
      database.execute('PRAGMA busy_timeout = 100');
      return {
        'claude': _tableExists(database, 'quota_snapshots')
            ? _readClaude(database)
            : null,
        'codex': _tableExists(database, 'account_quota_window_snapshots')
            ? _readCodex(database)
            : null,
      };
    } finally {
      database.close();
    }
  }
}

bool _tableExists(Database database, String tableName) {
  return database
      .select(
        '''
      SELECT 1
      FROM sqlite_master
      WHERE type = 'table' AND name = ?
      LIMIT 1
    ''',
        [tableName],
      )
      .isNotEmpty;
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

Map<String, Object?>? _readCodex(Database database) {
  final rows = database.select('''
    SELECT
      observed_at_ms,
      source_version,
      bucket_key,
      limit_id,
      limit_name,
      window_slot,
      used_percent,
      window_duration_mins,
      resets_at_ms
    FROM account_quota_window_snapshots
    WHERE provider = 'codex'
      AND observed_at_ms = (
        SELECT max(observed_at_ms)
        FROM account_quota_window_snapshots
        WHERE provider = 'codex'
      )
    ORDER BY
      bucket_key COLLATE BINARY,
      CASE window_slot
        WHEN 'primary' THEN 0
        WHEN 'secondary' THEN 1
        ELSE 2
      END,
      window_slot COLLATE BINARY
  ''');
  if (rows.isEmpty) {
    return null;
  }

  return {
    'observedAt': _requiredTimestamp(rows.first['observed_at_ms']),
    'windows': [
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
    ],
  };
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
