import 'package:sqlite3/sqlite3.dart';

import 'sqlite_table_support.dart';

/// One observation of a single quota window.
typedef _Sample = ({
  int observedAtMs,
  double usedPercent,
  int? resetsAtMs,
  int? windowMinutes,
});

/// Reports every point where a provider re-issued a quota window.
///
/// A re-issue is usage falling *and* the boundary jumping further ahead than
/// elapsed time explains. Both halves are required, because each one alone
/// reports events that did not happen: Claude's trailing windows shed old
/// usage while the boundary stays put, and the Codex `codex` bucket advances
/// `resets_at` on every capture without anything resetting.
///
/// Each re-issue is then measured against the boundary the previous
/// observation had advertised. One that arrives before that boundary is the
/// provider diverging from what it predicted, which is the case worth acting
/// on; one at or after it is the window rolling over on schedule.
final class SqliteQuotaResetReader {
  const SqliteQuotaResetReader();

  Map<String, Object?> read(String databasePath, {DateTime? now}) {
    final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    try {
      database.execute('PRAGMA busy_timeout = 100');
      return {
        'claude': tableExists(database, 'quota_snapshots')
            ? _readClaude(database)
            : null,
        'codex': tableExists(database, 'account_quota_window_snapshots')
            ? _readCodex(database)
            : null,
        if (tableExists(database, 'antigravity_snapshots'))
          'antigravity': _readAntigravity(database, now ?? DateTime.now()),
      };
    } finally {
      database.close();
    }
  }
}

const _antigravityFreshness = Duration(minutes: 10);

List<Map<String, Object?>> _readAntigravity(Database database, DateTime now) {
  final nowMs = now.millisecondsSinceEpoch;
  final maxAge = _antigravityFreshness.inMilliseconds;
  final rows = database.select(
    '''
      SELECT observed_at_ms, error, five_hour_used, weekly_used
      FROM antigravity_snapshots
      WHERE source = 'agy' AND observed_at_ms > ? AND observed_at_ms <= ?
      ORDER BY observed_at_ms
    ''',
    [nowMs - 2 * maxAge, nowMs],
  );

  final events = <Map<String, Object?>>[];
  for (final (window, column) in const [
    ('gemini:fiveHour', 'five_hour_used'),
    ('gemini:sevenDay', 'weekly_used'),
  ]) {
    (num, int)? previous;
    for (final row in rows) {
      final used = row[column];
      if (row['error'] != null || used is! num) {
        previous = null;
        continue;
      }
      final observedAt = _requiredInt(row['observed_at_ms']);
      final exhausted = used == 100;
      if (previous case (final before, final beforeAt)
          when observedAt - beforeAt < maxAge &&
              nowMs - observedAt < maxAge &&
              exhausted != (before == 100)) {
        events.add({
          'observedAt': _iso(observedAt),
          'window': window,
          'kind': exhausted ? 'exhausted' : 'recovered',
        });
      }
      previous = (used, observedAt);
    }
  }
  return _sorted(events, 'window');
}

List<Map<String, Object?>> _readClaude(Database database) {
  final rows = database.select('''
    SELECT
      ${accountColumn(database, 'quota_snapshots')} AS account_key,
      observed_at_ms,
      five_hour_used_percentage,
      five_hour_resets_at_ms,
      seven_day_used_percentage,
      seven_day_resets_at_ms
    FROM quota_snapshots
    WHERE provider = 'claude'
    ORDER BY observed_at_ms, id
  ''');

  const windows = [
    ('fiveHour', 'five_hour_used_percentage', 'five_hour_resets_at_ms'),
    ('sevenDay', 'seven_day_used_percentage', 'seven_day_resets_at_ms'),
  ];

  final events = <Map<String, Object?>>[];
  final groups = <String?, List<Row>>{};
  for (final row in rows) {
    groups.putIfAbsent(row['account_key'] as String?, () => []).add(row);
  }
  for (final group in groups.entries) {
    for (final (name, usedColumn, resetsColumn) in windows) {
      final samples = group.value
          .map((row) => _sample(row, usedColumn, resetsColumn))
          .toList(growable: false);
      for (final (previous, current, shift) in _reissues(samples)) {
        events.add({
          'observedAt': _iso(current.observedAtMs),
          'window': name,
          if (group.key != null) 'accountKey': group.key,
          'previousUsedPercent': previous.usedPercent,
          'usedPercent': current.usedPercent,
          'resetShiftMinutes': shift,
          ..._prediction(previous, current),
        });
      }
    }
  }
  return _sorted(events, 'window');
}

List<Map<String, Object?>> _readCodex(Database database) {
  final rows = database.select('''
    SELECT
      ${accountColumn(database, 'account_quota_window_snapshots')} AS account_key,
      observed_at_ms,
      bucket_key,
      window_slot,
      used_percent,
      window_duration_mins,
      resets_at_ms
    FROM account_quota_window_snapshots
    WHERE provider = 'codex'
    ORDER BY bucket_key, window_slot, observed_at_ms
  ''');

  final series = <(String, String, String?), List<_Sample?>>{};
  for (final row in rows) {
    final key = (
      row['bucket_key'] as String,
      row['window_slot'] as String,
      row['account_key'] as String?,
    );
    series
        .putIfAbsent(key, () => [])
        .add(
          _sample(
            row,
            'used_percent',
            'resets_at_ms',
            windowColumn: 'window_duration_mins',
          ),
        );
  }

  final events = <Map<String, Object?>>[];
  for (final entry in series.entries) {
    for (final (previous, current, shift) in _reissues(entry.value)) {
      events.add({
        'observedAt': _iso(current.observedAtMs),
        'bucketKey': entry.key.$1,
        'windowSlot': entry.key.$2,
        if (entry.key.$3 != null) 'accountKey': entry.key.$3,
        'previousUsedPercent': previous.usedPercent,
        'usedPercent': current.usedPercent,
        'resetShiftMinutes': shift,
        'windowMinutes': current.windowMinutes,
        ..._prediction(previous, current),
      });
    }
  }
  return _sorted(events, 'bucketKey');
}

/// Yields each re-issue with the boundary shift that identified it.
///
/// An observation that carries no percentage is skipped rather than ending
/// the series, because Claude drops the five-hour window from the payload at
/// the moment that window resets. Ending the series there would discard the
/// one transition this exists to find. Skipping stays sound because the shift
/// subtracts the real elapsed time across whatever gap the skip leaves.
/// An unknown boundary cannot confirm a re-issue, so it is not reported.
Iterable<(_Sample, _Sample, int)> _reissues(List<_Sample?> samples) sync* {
  _Sample? previous;
  for (final sample in samples) {
    if (sample == null) {
      continue;
    }
    if (previous != null && sample.usedPercent < previous.usedPercent) {
      final shift = _resetShiftMinutes(previous, sample);
      if (shift != null && shift > 0) {
        yield (previous, sample, shift);
      }
    }
    previous = sample;
  }
}

_Sample? _sample(
  Row row,
  String usedColumn,
  String resetsColumn, {
  String? windowColumn,
}) {
  final used = row[usedColumn];
  if (used is! num) {
    return null;
  }
  return (
    observedAtMs: _requiredInt(row['observed_at_ms']),
    usedPercent: used.toDouble(),
    resetsAtMs: _optionalInt(row[resetsColumn]),
    windowMinutes: windowColumn == null
        ? null
        : _optionalInt(row[windowColumn]),
  );
}

/// The boundary the earlier observation advertised, and whether the quota
/// came back before it.
///
/// A recovery at or after the advertised boundary is the window rolling over
/// on schedule. One before it means the provider re-issued the window early,
/// which is the divergence worth acting on. After a gap long enough that the
/// advertised boundary is already past, there is no evidence either way, so
/// the recovery is not called early.
Map<String, Object?> _prediction(_Sample previous, _Sample current) {
  final predicted = previous.resetsAtMs!;
  return {
    'predictedResetAt': _iso(predicted),
    'early': current.observedAtMs < predicted,
  };
}

/// The part of the boundary move that elapsed time does not explain.
int? _resetShiftMinutes(_Sample previous, _Sample current) {
  final before = previous.resetsAtMs;
  final after = current.resetsAtMs;
  if (before == null || after == null) {
    return null;
  }
  final observed = current.observedAtMs - previous.observedAtMs;
  return ((after - before) - observed) ~/ Duration.millisecondsPerMinute;
}

List<Map<String, Object?>> _sorted(
  List<Map<String, Object?>> events,
  String tieBreaker,
) {
  events.sort((first, second) {
    final byTime = (first['observedAt']! as String).compareTo(
      second['observedAt']! as String,
    );
    return byTime != 0
        ? byTime
        : (first[tieBreaker]! as String).compareTo(
            second[tieBreaker]! as String,
          );
  });
  return events;
}

String _iso(int milliseconds) => DateTime.fromMillisecondsSinceEpoch(
  milliseconds,
  isUtc: true,
).toIso8601String();

int _requiredInt(Object? value) {
  if (value is int) {
    return value;
  }
  throw const FormatException('Stored integer is missing or invalid.');
}

int? _optionalInt(Object? value) {
  if (value == null) {
    return null;
  }
  return _requiredInt(value);
}
