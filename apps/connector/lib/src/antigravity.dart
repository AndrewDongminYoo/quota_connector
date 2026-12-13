import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

typedef _Window = ({double used, int? reset});
typedef _Result = ({int exitCode, Map<String, Object> payload});

final class CaptureAntigravityCommand {
  CaptureAntigravityCommand({
    this.executable = 'agy',
    this.timeout = const Duration(seconds: 20),
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;
  final String executable;
  final Duration timeout;
  final DateTime Function() clock;

  Future<_Result> run(List<String> args) async {
    if (args.length != 2 ||
        args.first != '--database' ||
        !args.last.startsWith('/')) {
      return (
        exitCode: 64,
        payload: {'accepted': false, 'error': 'invalid_input'},
      );
    }
    String? error;
    var windows = <String, _Window>{};
    try {
      windows = await _read();
    } on ProcessException {
      error = 'agy_unavailable';
    } on TimeoutException {
      error = 'agy_timeout';
    } on FormatException {
      error = 'invalid_response';
    } on _AgyFailure {
      error = 'agy_failed';
    } on IOException {
      error = 'agy_failed';
    }
    try {
      final db = sqlite3.open(args.last);
      try {
        db.execute('PRAGMA busy_timeout = 100');
        db.execute('''
CREATE TABLE IF NOT EXISTS antigravity_snapshots (
  observed_at_ms INTEGER PRIMARY KEY,
  source TEXT NOT NULL CHECK(source = 'agy'),
  error TEXT,
  five_hour_used REAL,
  five_hour_reset INTEGER,
  weekly_used REAL,
  weekly_reset INTEGER
)
''');
        db.execute(
          '''INSERT INTO antigravity_snapshots
(observed_at_ms,source,error,five_hour_used,five_hour_reset,weekly_used,weekly_reset)
VALUES (?, 'agy', ?, ?, ?, ?, ?)''',
          [
            clock().millisecondsSinceEpoch,
            error,
            windows['5h']?.used,
            windows['5h']?.reset,
            windows['weekly']?.used,
            windows['weekly']?.reset,
          ],
        );
      } finally {
        db.close();
      }
    } on SqliteException {
      error = 'persistence_failed';
    }
    return (
      exitCode: error == null ? 0 : 1,
      payload: {
        'accepted': error == null,
        'provider': 'antigravity',
        if (error != null) 'error': error,
        if (error == null) 'windows': windows.length,
      },
    );
  }

  Future<Map<String, _Window>> _read() async {
    final process = await Process.start(executable, ['usage', '--json']);
    unawaited(process.stdin.close());
    final stdout = process.stdout.transform(utf8.decoder).join();
    final stderr = process.stderr.drain<void>();
    try {
      final (output, _, code) = await (
        stdout,
        stderr,
        process.exitCode,
      ).wait.timeout(timeout);
      if (code != 0) throw const _AgyFailure();
      return _parse(jsonDecode(output));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      rethrow;
    } on ParallelWaitError {
      throw const FormatException();
    }
  }
}

final class _AgyFailure implements Exception {
  const _AgyFailure();
}

Map<String, _Window> _parse(Object? json) {
  if (json case {'command': {'data': {'groups': List groups}}}) {
    final matches = groups.whereType<Map>().where(
      (g) => g['name'] == 'Gemini Models',
    );
    if (matches.isEmpty) return {};
    if (matches.length != 1 || matches.single['buckets'] is! List) {
      throw const FormatException();
    }
    final result = <String, _Window>{};
    for (final bucket in matches.single['buckets'] as List) {
      if (bucket is! Map) throw const FormatException();
      final key = bucket['window'];
      if (key != 'weekly' && key != '5h') continue;
      final fraction = bucket['remaining_fraction'];
      if (fraction == null) continue;
      if (fraction is! num ||
          fraction < 0 ||
          fraction > 1 ||
          result.containsKey(key)) {
        throw const FormatException();
      }
      final reset = bucket['reset_time'];
      if (reset != null && reset is! String) throw const FormatException();
      final date = reset == null ? null : DateTime.parse(reset as String);
      if (date != null && !date.isUtc) throw const FormatException();
      result[key as String] = (
        used: (1 - fraction) * 100.0,
        reset: date?.millisecondsSinceEpoch,
      );
    }
    return result;
  }
  throw const FormatException();
}
