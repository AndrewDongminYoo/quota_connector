import 'package:sqlite3/sqlite3.dart';

import 'sqlite_table_support.dart';

/// One observation of a single quota window.
typedef _Sample = ({int observedAtMs, double usedPercent, int? resetsAtMs});

/// How far back the reader looks when classifying and projecting.
///
/// The bound keeps the query small and makes the rate describe the recent
/// pace: a seven-day window would otherwise average a burst away across days,
/// and a five-hour window fits inside the bound anyway.
const _lookback = Duration(hours: 24);

/// How many transitions decide the boundary classification.
const _boundaryTransitions = 12;

/// Two observations whose reset times differ by no more than this much of the
/// elapsed time between them count as the boundary sliding with the clock.
const _slideTolerance = Duration(seconds: 60);

/// The fewest observations that may back a projection.
const _minimumProjectionSamples = 3;

/// Builds the client-facing state document.
///
/// The interpretation lives here rather than in the client because the stored
/// numbers mislead when read raw. Claude's windows trail the recent past, so
/// usage falls on its own while the boundary stays put, and one Codex bucket
/// advances its reset time on every capture so the countdown it implies never
/// reaches zero. A client that re-derived any of this would get it wrong.
final class SqliteClientStateReader {
  const SqliteClientStateReader({this.schemaVersion = 2});

  final int schemaVersion;

  Map<String, Object?> read(String databasePath, {required DateTime now}) {
    final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    try {
      database.execute('PRAGMA busy_timeout = 100');
      // One snapshot for every query: a capture stored between two of them
      // would make current windows look omitted.
      database.execute('BEGIN');
      final since = now.subtract(_lookback).millisecondsSinceEpoch;
      final entries = <Map<String, Object?>>[
        if (tableExists(database, 'antigravity_snapshots'))
          ..._antigravityProvider(database, since),
        if (tableExists(database, 'quota_snapshots'))
          for (final account in _accounts(database, 'quota_snapshots', since))
            ..._claudeProvider(database, since, account),
        if (tableExists(database, 'account_quota_window_snapshots'))
          for (final account in _codexAccounts(database, since))
            ..._codexProvider(database, since, account),
      ];
      final latest = <String, Map<String, Object?>>{};
      final others = <Map<String, Object?>>[];
      for (final entry in entries) {
        final provider = entry['provider'] as String;
        if (latest.containsKey(provider)) {
          others.add(entry);
        } else {
          latest[provider] = entry;
        }
      }
      // The latest attempt describes collector health even when login failed.
      if (tableExists(database, 'account_quota_capture_attempts')) {
        final capture = _latestCapture(database);
        if (capture != null) {
          final codex = latest.putIfAbsent(
            'codex',
            () => {
              'provider': 'codex',
              'observedAt': _iso(capture.observedAtMs),
              'service': _service(database, 'codex'),
              'windows': const [],
            },
          );
          codex['capture'] = {'status': capture.status, 'error': capture.error};
        }
      }
      return {
        'schemaVersion': schemaVersion,
        // Millisecond precision throughout: Dart emits microseconds here
        // while every other timestamp comes from a stored millisecond value,
        // and a strict ISO-8601 parser on the client rejects the six-digit
        // fraction.
        'generatedAt': _iso(now.toUtc().millisecondsSinceEpoch),
        'providers': latest.values.toList(),
        if (others.isNotEmpty) 'otherAccounts': others,
      };
    } finally {
      database.close();
    }
  }
}

// --------------------------------------------------------------- providers

Iterable<Map<String, Object?>> _antigravityProvider(
  Database db,
  int since,
) sync* {
  final rows = db.select(
    'SELECT * FROM antigravity_snapshots WHERE observed_at_ms >= ? ORDER BY observed_at_ms',
    [since],
  );
  if (rows.isEmpty) return;
  final last = rows.last;
  final windows = <Map<String, Object?>>[];
  for (final (key, column, minutes) in [
    ('fiveHour', 'five_hour', 300),
    ('sevenDay', 'weekly', 10080),
  ]) {
    if (last['${column}_used'] == null) continue;
    final samples = _samples(rows, '${column}_used', '${column}_reset');
    windows.add({
      ..._window('gemini:$key', samples),
      'windowDurationMins': minutes,
    });
  }
  yield {
    'provider': 'antigravity',
    'source': 'agy',
    'observedAt': _iso(last['observed_at_ms'] as int),
    'capture': {
      'status': last['error'] == null ? 'complete' : 'failed',
      'error': last['error'],
    },
    'service': null,
    'windows': windows,
  };
}

Iterable<String?> _accounts(Database database, String table, int since) {
  if (!hasAccountKey(database, table)) return [null];
  return database
      .select(
        'SELECT account_key FROM $table WHERE observed_at_ms >= ? GROUP BY account_key ORDER BY MAX(observed_at_ms) DESC, account_key COLLATE BINARY DESC',
        [since],
      )
      .map((row) => row['account_key'] as String?);
}

/// Codex accounts by latest reading, where a complete capture without windows
/// is a reading too.
Iterable<String?> _codexAccounts(Database database, int since) {
  const windows = 'account_quota_window_snapshots';
  const attempts = 'account_quota_capture_attempts';
  if (!tableExists(database, attempts)) {
    return _accounts(database, windows, since);
  }
  return database
      .select(
        '''
        SELECT account_key FROM (
          SELECT ${accountColumn(database, windows)} AS account_key,
            observed_at_ms
          FROM $windows
          WHERE provider = 'codex' AND observed_at_ms >= ?
          UNION ALL
          SELECT ${accountColumn(database, attempts)}, observed_at_ms
          FROM $attempts
          WHERE provider = 'codex' AND status = 'complete'
            AND observed_at_ms >= ?
        )
        GROUP BY account_key
        ORDER BY MAX(observed_at_ms) DESC, account_key COLLATE BINARY DESC
      ''',
        [since, since],
      )
      .map((row) => row['account_key'] as String?);
}

Iterable<Map<String, Object?>> _claudeProvider(
  Database database,
  int since,
  String? account,
) {
  final rows = database.select(
    '''
    SELECT
      observed_at_ms,
      five_hour_used_percentage,
      five_hour_resets_at_ms,
      seven_day_used_percentage,
      seven_day_resets_at_ms
    FROM quota_snapshots
    WHERE provider = 'claude' AND observed_at_ms >= ?
      AND ${accountColumn(database, 'quota_snapshots')} IS ?
    ORDER BY observed_at_ms, id
  ''',
    [since, account],
  );
  if (rows.isEmpty) {
    return const [];
  }

  const definitions = [
    ('fiveHour', 'five_hour_used_percentage', 'five_hour_resets_at_ms'),
    ('sevenDay', 'seven_day_used_percentage', 'seven_day_resets_at_ms'),
  ];

  final windows = <Map<String, Object?>>[];
  var observedAtMs = 0;
  for (final (key, usedColumn, resetsColumn) in definitions) {
    final samples = _samples(rows, usedColumn, resetsColumn);
    if (samples.isEmpty) {
      continue;
    }
    observedAtMs = observedAtMs > samples.last.observedAtMs
        ? observedAtMs
        : samples.last.observedAtMs;
    windows.add(_window(key, samples));
  }
  if (windows.isEmpty) {
    return const [];
  }

  return [
    {
      'provider': 'claude', if (account != null) 'accountKey': account,
      'observedAt': _iso(observedAtMs),
      // The status line writes observations directly, so Claude records no
      // capture attempts and a stale observation time is its only signal.
      'capture': null,
      'service': _service(database, 'claude'),
      'windows': windows,
    },
  ];
}

Iterable<Map<String, Object?>> _codexProvider(
  Database database,
  int since,
  String? account,
) {
  final durations = <String, int?>{};
  final series = <String, List<_Sample>>{};
  var observedAtMs = 0;
  final rows = database.select(
    '''
      SELECT observed_at_ms, bucket_key, window_slot, used_percent, resets_at_ms, window_duration_mins
      FROM account_quota_window_snapshots
      WHERE provider = 'codex' AND observed_at_ms >= ?
        AND ${accountColumn(database, 'account_quota_window_snapshots')} IS ?
      ORDER BY bucket_key, window_slot, observed_at_ms
    ''',
    [since, account],
  );
  for (final row in rows) {
    final key = '${row['bucket_key']}:${row['window_slot']}';
    final sample = _sample(row, 'used_percent', 'resets_at_ms');
    if (sample == null) {
      continue;
    }
    final duration = row['window_duration_mins'] as int?;
    if (durations[key] != duration) series.remove(key);
    durations[key] = duration;
    series.putIfAbsent(key, () => []).add(sample);
    observedAtMs = observedAtMs > sample.observedAtMs
        ? observedAtMs
        : sample.observedAtMs;
  }

  // A complete capture lists every window that applies, so an older one no
  // longer does. A degraded capture is partial and proves nothing.
  final completeAtMs = tableExists(database, 'account_quota_capture_attempts')
      ? _latestCompleteCapture(database, since, account)
      : observedAtMs;
  if (completeAtMs != null) {
    series.removeWhere(
      (_, samples) => samples.last.observedAtMs < completeAtMs,
    );
    if (completeAtMs > observedAtMs) observedAtMs = completeAtMs;
  }
  if (observedAtMs == 0) return const [];
  final keys = series.keys.toList()..sort();
  return [
    {
      'provider': 'codex',
      if (account != null) 'accountKey': account,
      'observedAt': _iso(observedAtMs),
      'capture': null,
      'service': _service(database, 'codex'),
      'windows': [
        for (final key in keys)
          {..._window(key, series[key]!), 'windowDurationMins': durations[key]},
      ],
    },
  ];
}

int? _latestCompleteCapture(Database database, int since, String? account) {
  final rows = database.select(
    '''
    SELECT MAX(observed_at_ms) AS latest
    FROM account_quota_capture_attempts
    WHERE provider = 'codex' AND status = 'complete' AND observed_at_ms >= ?
      AND ${accountColumn(database, 'account_quota_capture_attempts')} IS ?
  ''',
    [since, account],
  );
  return rows.single['latest'] as int?;
}

typedef _Capture = ({int observedAtMs, String status, String? error});

_Capture? _latestCapture(Database database) {
  final account = accountColumn(database, 'account_quota_capture_attempts');
  final rows = database.select('''
    SELECT observed_at_ms, status, error_category, $account AS account_key
    FROM account_quota_capture_attempts
    WHERE provider = 'codex'
    ORDER BY observed_at_ms DESC, account_key COLLATE BINARY DESC
    LIMIT 1
  ''');
  if (rows.isEmpty) {
    return null;
  }
  final row = rows.single;
  return (
    observedAtMs: row['observed_at_ms'] as int,
    status: row['status'] as String,
    error: row['error_category'] as String?,
  );
}

// ------------------------------------------------------------------ service

/// The latest status poll for a provider, or null when none was recorded.
///
/// Its observation time is independent of the provider's own, because the two
/// jobs run on separate schedules and a client must be able to say the status
/// is stale while the numbers are current.
Map<String, Object?>? _service(Database database, String provider) {
  if (!tableExists(database, 'provider_status_poll_attempts')) {
    return null;
  }
  final attempts = database.select(
    '''
    SELECT observed_at_ms, status, error_category
    FROM provider_status_poll_attempts
    WHERE provider = ?
    ORDER BY observed_at_ms DESC
    LIMIT 1
  ''',
    [provider],
  );
  if (attempts.isEmpty) {
    return null;
  }
  final attempt = attempts.single;
  final status = attempt['status'] as String;
  final error = attempt['error_category'] as String?;
  if ((status == 'complete') != (error == null)) {
    throw const FormatException('Stored poll status is inconsistent.');
  }
  final observedAtMs = attempt['observed_at_ms'] as int;
  final components =
      tableExists(database, 'provider_status_component_snapshots')
      ? database.select(
          '''
          SELECT component_name, component_status
          FROM provider_status_component_snapshots
          WHERE provider = ? AND observed_at_ms = ?
          ORDER BY component_name
        ''',
          [provider, observedAtMs],
        )
      : const <Row>[];
  return {
    'observedAt': _iso(observedAtMs),
    'poll': {'status': status, 'error': error},
    'components': [
      for (final row in components)
        {'name': row['component_name'], 'status': row['component_status']},
    ],
  };
}

// ----------------------------------------------------------------- windows

Map<String, Object?> _window(String key, List<_Sample> samples) {
  final latest = samples.last;
  final boundary = _classifyBoundary(samples);
  final group = _currentBoundaryGroup(samples);
  return {
    'key': key,
    'usedPercent': _rounded(latest.usedPercent),
    'resetsAt': latest.resetsAtMs == null ? null : _iso(latest.resetsAtMs!),
    'boundary': boundary,
    'projection': _projection(
      samples,
      group,
      boundary: boundary,
      latest: latest,
    ),
  };
}

/// Decides whether the reset time this window reports is a real deadline.
///
/// The verdict comes from the transitions between observations rather than
/// from the latest one, because the transition straight after a re-issue moves
/// with the clock on a series that is otherwise fixed. One held transition is
/// enough to decide `fixed`, since a sliding series never holds even once.
String _classifyBoundary(List<_Sample> samples) {
  final recent = samples.length <= _boundaryTransitions + 1
      ? samples
      : samples.sublist(samples.length - _boundaryTransitions - 1);
  if (recent.length < 2) {
    return 'unknown';
  }

  var held = 0;
  var slid = 0;
  for (var index = 1; index < recent.length; index++) {
    final before = recent[index - 1].resetsAtMs;
    final after = recent[index].resetsAtMs;
    if (before == null || after == null) {
      continue;
    }
    if (after == before) {
      held++;
      continue;
    }
    final elapsed = recent[index].observedAtMs - recent[index - 1].observedAtMs;
    if ((after - before - elapsed).abs() <= _slideTolerance.inMilliseconds) {
      slid++;
    }
  }

  if (held > 0) {
    return 'fixed';
  }
  if (slid >= _minimumProjectionSamples) {
    return 'sliding';
  }
  return 'unknown';
}

/// The contiguous tail of observations sharing the current reset time.
List<_Sample> _currentBoundaryGroup(List<_Sample> samples) {
  final boundary = samples.last.resetsAtMs;
  var start = samples.length - 1;
  while (start > 0 && samples[start - 1].resetsAtMs == boundary) {
    start--;
  }
  return samples.sublist(start);
}

/// Answers whether the current pace runs out before the window turns over.
///
/// The object is always present so a client branches on one field rather than
/// on two shapes, and `sampleCount` always reports how many observations were
/// available so a weak reading can be shown as weak.
Map<String, Object?> _projection(
  List<_Sample> samples,
  List<_Sample> group, {
  required String boundary,
  required _Sample latest,
}) {
  // A sliding series never repeats a boundary, so its group is always one
  // observation; the honest count there is everything the lookback held.
  final sampleCount = boundary == 'fixed' ? group.length : samples.length;
  final resetsAtMs = latest.resetsAtMs;
  if (boundary != 'fixed' ||
      resetsAtMs == null ||
      group.length < _minimumProjectionSamples) {
    return {
      'usedPercentAtReset': null,
      'exhaustedAt': null,
      'sampleCount': sampleCount,
    };
  }

  final first = group.first;
  final elapsedMs = latest.observedAtMs - first.observedAtMs;
  final remainingMs = resetsAtMs - latest.observedAtMs;
  if (elapsedMs <= 0 || remainingMs <= 0) {
    return {
      'usedPercentAtReset': _rounded(latest.usedPercent),
      'exhaustedAt': null,
      'sampleCount': sampleCount,
    };
  }

  final ratePerMs = (latest.usedPercent - first.usedPercent) / elapsedMs;
  if (ratePerMs <= 0) {
    // A trailing window sheds old usage, so a falling rate is normal and
    // extending it would project into the past.
    return {
      'usedPercentAtReset': _rounded(latest.usedPercent),
      'exhaustedAt': null,
      'sampleCount': sampleCount,
    };
  }

  final projected = latest.usedPercent + ratePerMs * remainingMs;
  final msTo100 = (100 - latest.usedPercent) / ratePerMs;
  final exhausts = msTo100 <= remainingMs;
  return {
    'usedPercentAtReset': _rounded(projected > 100 ? 100 : projected),
    'exhaustedAt': exhausts
        ? _iso(latest.observedAtMs + msTo100.round())
        : null,
    'sampleCount': sampleCount,
  };
}

// ----------------------------------------------------------------- samples

List<_Sample> _samples(List<Row> rows, String usedColumn, String resetsColumn) {
  final samples = <_Sample>[];
  for (final row in rows) {
    final sample = _sample(row, usedColumn, resetsColumn);
    if (sample != null) {
      samples.add(sample);
    }
  }
  return samples;
}

_Sample? _sample(Row row, String usedColumn, String resetsColumn) {
  final used = row[usedColumn];
  if (used is! num) {
    return null;
  }
  return (
    observedAtMs: row['observed_at_ms'] as int,
    usedPercent: used.toDouble(),
    resetsAtMs: row[resetsColumn] as int?,
  );
}

/// Rounds to one decimal place and drops a trailing zero.
///
/// A stored percentage is a SQLite real that carries float noise, and the live
/// database holds `56.00000000000001`; the providers report at most one
/// decimal place, so rounding there loses nothing.
num _rounded(double value) {
  final rounded = (value * 10).round() / 10;
  return rounded == rounded.roundToDouble() ? rounded.round() : rounded;
}

String _iso(int milliseconds) => DateTime.fromMillisecondsSinceEpoch(
  milliseconds,
  isUtc: true,
).toIso8601String();
