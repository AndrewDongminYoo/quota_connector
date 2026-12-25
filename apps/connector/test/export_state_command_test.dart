import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/export_state_command.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;
  late String outputPath;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'export-state-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
    outputPath = '${temporaryDirectory.path}/out/quota-state.json';
    await Directory('${temporaryDirectory.path}/out').create();
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test('reports a boundary that held as fixed', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );

    expect(window['boundary'], 'fixed');
  });

  test('reports a boundary that moves with the clock as sliding', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    // The reset time advances by exactly the sampling interval every capture,
    // so the countdown it implies never reaches zero.
    for (var index = 0; index < 8; index++) {
      final observedAt = _minutesFromNow(-40 + index * 5);
      _insertCodexWindow(
        database,
        observedAt: observedAt,
        usedPercent: 20,
        resetsAt: observedAt.add(const Duration(minutes: 300)),
      );
    }
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'codex',
      'codex:primary',
    );

    expect(window['windowDurationMins'], 300);
    expect(window['boundary'], 'sliding');
  });

  test('keeps a series fixed across a re-issue that jumped it', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // Six observations under one boundary, then a re-issue jumps it, then five
    // more hold the new one. The transition straight after the jump is the
    // latest kind of move, and it must not read as a slide.
    // Each boundary is computed once. Calling the helper inside the loop would
    // land a few milliseconds apart on every row, so no transition would hold
    // and the classification would flip between runs.
    final retiredBoundary = _minutesFromNow(-35);
    final currentBoundary = _hoursFromNow(4);
    for (final (minutesAgo, used) in [(-60, 40.0), (-50, 55.0), (-40, 70.0)]) {
      _insertClaudeRow(
        database,
        observedAt: _minutesFromNow(minutesAgo),
        fiveHourUsed: used,
        fiveHourResetsAt: retiredBoundary,
      );
    }
    for (final (minutesAgo, used) in [(-30, 2.0), (-20, 5.0), (-10, 8.0)]) {
      _insertClaudeRow(
        database,
        observedAt: _minutesFromNow(minutesAgo),
        fiveHourUsed: used,
        fiveHourResetsAt: currentBoundary,
      );
    }
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );

    expect(window['boundary'], 'fixed');
  });

  test('withholds a projection for a sliding window', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    for (var index = 0; index < 8; index++) {
      final observedAt = _minutesFromNow(-40 + index * 5);
      _insertCodexWindow(
        database,
        observedAt: observedAt,
        usedPercent: 10.0 + index,
        resetsAt: observedAt.add(const Duration(minutes: 300)),
      );
    }
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'codex',
      'codex:primary',
    );
    final projection = window['projection']! as Map<String, Object?>;

    expect(window['boundary'], 'sliding');
    expect(projection['usedPercentAtReset'], isNull);
    expect(projection['exhaustedAt'], isNull);
    expect(projection['sampleCount'], 8);
  });

  test('projects a rising series above its current value', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // Ten points per hour for an hour, with two hours left to run.
    _climb(
      database,
      from: 20,
      to: 30,
      resetsAt: _hoursFromNow(2),
      startMinutesAgo: -60,
      steps: 7,
    );
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );
    final projection = window['projection']! as Map<String, Object?>;

    expect(window['usedPercent'], 30);
    expect(projection['usedPercentAtReset'], greaterThan(45));
    expect(projection['usedPercentAtReset'], lessThan(55));
    expect(projection['exhaustedAt'], isNull);
    expect(projection['sampleCount'], 7);
  });

  test('names the moment a steep series reaches its limit', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // Sixty points per hour with two hours to go: it runs out well before the
    // window turns over.
    _climb(
      database,
      from: 20,
      to: 80,
      resetsAt: _hoursFromNow(2),
      startMinutesAgo: -60,
      steps: 7,
    );
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );
    final projection = window['projection']! as Map<String, Object?>;

    expect(projection['usedPercentAtReset'], 100);
    final exhaustedAt = DateTime.parse(projection['exhaustedAt']! as String);
    expect(exhaustedAt.isAfter(DateTime.now().toUtc()), isTrue);
    expect(
      exhaustedAt.isBefore(
        DateTime.now().toUtc().add(const Duration(hours: 2)),
      ),
      isTrue,
    );
  });

  test('withholds a projection backed by fewer than three observations', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(
      database,
      from: 20,
      to: 25,
      resetsAt: _hoursFromNow(2),
      startMinutesAgo: -10,
      steps: 2,
    );
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );
    final projection = window['projection']! as Map<String, Object?>;

    expect(projection['usedPercentAtReset'], isNull);
    expect(projection['exhaustedAt'], isNull);
    expect(projection['sampleCount'], 2);
  });

  test('holds a falling series at its current value', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // A trailing window sheds old usage, so the percentage falls without any
    // reset. Extending that rate would project into the past.
    _climb(
      database,
      from: 50,
      to: 30,
      resetsAt: _hoursFromNow(2),
      startMinutesAgo: -60,
      steps: 7,
    );
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );
    final projection = window['projection']! as Map<String, Object?>;

    expect(projection['usedPercentAtReset'], 30);
    expect(projection['exhaustedAt'], isNull);
  });

  test('rounds a percentage that carries float noise', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    // The noise-carrying observation has to be the latest one, because that is
    // the value the document reports.
    final boundary = _hoursFromNow(2);
    for (final (minutesAgo, used) in [
      (-10, 50.0),
      (-5, 53.0),
      (-1, 56.00000000000001),
    ]) {
      _insertClaudeRow(
        database,
        observedAt: _minutesFromNow(minutesAgo),
        fiveHourUsed: used,
        fiveHourResetsAt: boundary,
      );
    }
    database.close();

    final window = _exportedWindow(
      databasePath,
      outputPath,
      'claude',
      'fiveHour',
    );

    expect(window['usedPercent'], 56);
  });

  test('keeps the session key and every path out of the document', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    database.close();

    _run(databasePath, outputPath);
    final text = File(outputPath).readAsStringSync();

    expect(text, isNot(contains(_sessionKey)));
    expect(text, isNot(contains(databasePath)));
    expect(text, isNot(contains(temporaryDirectory.path)));
  });

  test('leaves an existing document intact when it cannot write', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    database.close();

    final first = _run(databasePath, outputPath);
    expect(first.exitCode, 0);
    final before = File(outputPath).readAsBytesSync();

    final destination = Directory('${temporaryDirectory.path}/out');
    Process.runSync('chmod', ['500', destination.path]);
    try {
      final second = _run(databasePath, outputPath);
      expect(second.exitCode, 1);
      expect(second.payload, {'accepted': false, 'error': 'export_failed'});
    } finally {
      Process.runSync('chmod', ['700', destination.path]);
    }

    expect(File(outputPath).readAsBytesSync(), before);
  });

  test('omits a Codex window that the latest capture no longer reports', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    for (final (minute, slot) in [
      (-10, 'primary'),
      (-10, 'secondary'),
      (-5, 'primary'),
    ]) {
      _insertCodexWindow(
        database,
        observedAt: _minutesFromNow(minute),
        slot: slot,
        usedPercent: 30,
        resetsAt: _hoursFromNow(48),
      );
    }
    database.close();

    _run(databasePath, outputPath);
    final providers = _document(outputPath)['providers']! as List;
    final windows = (providers.single as Map)['windows'] as List;

    expect(windows.map((window) => (window as Map)['key']), ['codex:primary']);
  });

  test('keeps a Codex window that only a degraded capture omits', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    _createCaptureAttempts(database);
    _insertAttempt(database, _minutesFromNow(-10), 'complete');
    _insertAttempt(database, _minutesFromNow(-5), 'degraded');
    for (final (minute, slot) in [
      (-10, 'primary'),
      (-10, 'secondary'),
      (-5, 'primary'),
    ]) {
      _insertCodexWindow(
        database,
        observedAt: _minutesFromNow(minute),
        slot: slot,
        usedPercent: 30,
        resetsAt: _hoursFromNow(48),
      );
    }
    database.close();

    _run(databasePath, outputPath);
    final providers = _document(outputPath)['providers']! as List;
    final windows = (providers.single as Map)['windows'] as List;

    expect(windows.map((window) => (window as Map)['key']), [
      'codex:primary',
      'codex:secondary',
    ]);
  });

  test('exports no Codex window after a complete capture without windows', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    _createCaptureAttempts(database);
    final latest = _minutesFromNow(-5);
    _insertAttempt(database, _minutesFromNow(-10), 'complete');
    _insertAttempt(database, latest, 'complete');
    _insertCodexWindow(
      database,
      observedAt: _minutesFromNow(-10),
      usedPercent: 30,
      resetsAt: _hoursFromNow(48),
    );
    database.close();

    _run(databasePath, outputPath);
    final providers = _document(outputPath)['providers']! as List;
    final codex = providers.single as Map;

    expect(codex['windows'], isEmpty);
    expect(
      DateTime.parse(codex['observedAt'] as String).millisecondsSinceEpoch,
      latest.millisecondsSinceEpoch,
    );
  });

  test('exports a database that holds one provider alone', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    for (var index = 0; index < 4; index++) {
      _insertCodexWindow(
        database,
        observedAt: _minutesFromNow(-20 + index * 5),
        usedPercent: 30.0 + index,
        resetsAt: _hoursFromNow(48),
      );
    }
    database.close();

    final result = _run(databasePath, outputPath);
    final document = _document(outputPath);
    final providers = document['providers']! as List;

    expect(result.exitCode, 0);
    expect(providers, hasLength(1));
    expect((providers.single as Map)['provider'], 'codex');
  });

  test('carries a schema version and a generation time', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    database.close();

    _run(databasePath, outputPath);
    final document = _document(outputPath);

    expect(document['schemaVersion'], 2);
    final generatedAt = document['generatedAt']! as String;
    expect(
      DateTime.parse(generatedAt).isUtc,
      isTrue,
      reason: 'the client compares it against its own clock',
    );
    // A strict ISO-8601 parser on the client rejects a six-digit fraction, and
    // Dart emits microseconds unless the value is built from milliseconds.
    expect(
      generatedAt,
      matches(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$'),
    );
    final claude = (document['providers']! as List).single as Map;
    expect(claude['capture'], isNull, reason: 'Claude records no attempts');
  });

  test('carries the latest poll as service', () {
    final database = sqlite3.open(databasePath);
    _createCodexSchema(database);
    _insertCodexWindow(
      database,
      observedAt: _minutesFromNow(-5),
      usedPercent: 20,
      resetsAt: _hoursFromNow(2),
    );
    _createStatusSchema(database);
    final older = _minutesFromNow(-10).millisecondsSinceEpoch;
    final latest = _minutesFromNow(-3).millisecondsSinceEpoch;
    database.execute('''
      INSERT INTO provider_status_poll_attempts
        (provider, observed_at_ms, status, error_category)
      VALUES ('codex', $older, 'failed', 'status_feed_unreachable'),
             ('codex', $latest, 'complete', NULL)
    ''');
    database.execute('''
      INSERT INTO provider_status_component_snapshots
        (provider, observed_at_ms, component_name, component_status)
      VALUES ('codex', $latest, 'Codex API', 'degraded_performance'),
             ('codex', $latest, 'CLI', 'brownout')
    ''');
    database.close();

    final document = _export(databasePath, outputPath);
    final provider = _exportedProvider(document, 'codex');

    expect(document['schemaVersion'], 2);
    expect(provider['service'], {
      'observedAt': DateTime.fromMillisecondsSinceEpoch(
        latest,
        isUtc: true,
      ).toIso8601String(),
      'poll': {'status': 'complete', 'error': null},
      'components': [
        {'name': 'CLI', 'status': 'brownout'},
        {'name': 'Codex API', 'status': 'degraded_performance'},
      ],
    });
  });

  test('carries a failed poll with no components', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    _createStatusSchema(database);
    final at = _minutesFromNow(-3).millisecondsSinceEpoch;
    database.execute('''
      INSERT INTO provider_status_poll_attempts
        (provider, observed_at_ms, status, error_category)
      VALUES ('claude', $at, 'failed', 'status_feed_malformed')
    ''');
    database.close();

    final provider = _exportedProvider(
      _export(databasePath, outputPath),
      'claude',
    );

    expect((provider['service']! as Map)['poll'], {
      'status': 'failed',
      'error': 'status_feed_malformed',
    });
    expect((provider['service']! as Map)['components'], isEmpty);
  });

  test('exports service as null without the status tables', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    database.close();

    final document = _export(databasePath, outputPath);

    expect(document['schemaVersion'], 2);
    expect(_exportedProvider(document, 'claude')['service'], isNull);
  });

  test('exports service as null for a provider with no poll rows', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    _createStatusSchema(database);
    database.close();

    expect(
      _exportedProvider(_export(databasePath, outputPath), 'claude')['service'],
      isNull,
    );
  });

  test('refuses an inconsistent stored poll', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    _climb(database, from: 10, to: 40, resetsAt: _hoursFromNow(2));
    // The CHECK constraint is deliberately left out so the reader's own guard
    // is what is under test.
    database.execute('''
      CREATE TABLE provider_status_poll_attempts (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        status TEXT NOT NULL,
        error_category TEXT,
        PRIMARY KEY (provider, observed_at_ms)
      )
    ''');
    database.execute('''
      INSERT INTO provider_status_poll_attempts VALUES ('claude', 1, 'complete', 'x')
    ''');
    database.close();

    final result = const ExportStateCommand().run([
      '--json',
      '--database',
      databasePath,
      '--output',
      outputPath,
    ]);

    expect(result.exitCode, 1);
    expect(File(outputPath).existsSync(), isFalse);
  });

  test('rejects a relative output path', () {
    final result = _run(databasePath, 'relative/quota-state.json');

    expect(result.exitCode, 64);
    expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
  });

  test('requires an output path', () {
    final database = sqlite3.open(databasePath);
    _createClaudeSchema(database);
    database.close();

    final result = const ExportStateCommand().run([
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 64);
    expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
  });
}

// ---------------------------------------------------------------- helpers

const _sessionKey = 'session-key-for-test-only';

ExportStateCommandResult _run(String databasePath, String outputPath) {
  return const ExportStateCommand().run([
    '--json',
    '--database',
    databasePath,
    '--output',
    outputPath,
  ]);
}

Map<String, Object?> _document(String outputPath) {
  return jsonDecode(File(outputPath).readAsStringSync())
      as Map<String, Object?>;
}

Map<String, Object?> _export(String databasePath, String outputPath) {
  final result = _run(databasePath, outputPath);
  expect(result.exitCode, 0, reason: 'export failed: ${result.payload}');
  return _document(outputPath);
}

void _createStatusSchema(Database database) {
  database.execute('''
    CREATE TABLE IF NOT EXISTS provider_status_poll_attempts (
      provider TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      status TEXT NOT NULL
        CHECK (status IN ('complete', 'degraded', 'failed')),
      error_category TEXT,
      PRIMARY KEY (provider, observed_at_ms),
      CHECK (
        (status = 'complete' AND error_category IS NULL)
        OR (status IN ('degraded', 'failed') AND error_category IS NOT NULL)
      )
    )
  ''');
  database.execute('''
    CREATE TABLE IF NOT EXISTS provider_status_component_snapshots (
      provider TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      component_name TEXT NOT NULL,
      component_status TEXT NOT NULL,
      PRIMARY KEY (provider, observed_at_ms, component_name)
    )
  ''');
}

Map<String, Object?> _exportedProvider(
  Map<String, Object?> document,
  String provider,
) {
  final providers = document['providers']! as List;
  return providers
      .cast<Map>()
      .firstWhere((entry) => entry['provider'] == provider)
      .cast<String, Object?>();
}

Map<String, Object?> _exportedWindow(
  String databasePath,
  String outputPath,
  String provider,
  String key,
) {
  final result = _run(databasePath, outputPath);
  expect(result.exitCode, 0, reason: 'export failed: ${result.payload}');
  final document = _document(outputPath);
  final providers = (document['providers']! as List)
      .cast<Map<String, Object?>>();
  final entry = providers.firstWhere((row) => row['provider'] == provider);
  final windows = (entry['windows']! as List).cast<Map<String, Object?>>();
  return windows.firstWhere((window) => window['key'] == key);
}

DateTime _minutesFromNow(int minutes) {
  return DateTime.now().toUtc().add(Duration(minutes: minutes));
}

DateTime _hoursFromNow(int hours) {
  return DateTime.now().toUtc().add(Duration(hours: hours));
}

/// Writes an evenly spaced Claude series moving from [from] to [to].
void _climb(
  Database database, {
  required double from,
  required double to,
  required DateTime resetsAt,
  int startMinutesAgo = -30,
  int steps = 7,
}) {
  final span = (to - from) / (steps - 1);
  final interval = startMinutesAgo.abs() ~/ (steps - 1);
  for (var index = 0; index < steps; index++) {
    _insertClaudeRow(
      database,
      observedAt: _minutesFromNow(startMinutesAgo + index * interval),
      fiveHourUsed: from + span * index,
      fiveHourResetsAt: resetsAt,
    );
  }
}

void _createClaudeSchema(Database database) {
  database.execute('''
    CREATE TABLE quota_snapshots (
      id INTEGER PRIMARY KEY,
      provider TEXT NOT NULL,
      session_key TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      five_hour_used_percentage REAL,
      five_hour_resets_at_ms INTEGER,
      seven_day_used_percentage REAL,
      seven_day_resets_at_ms INTEGER
    )
  ''');
}

void _createCodexSchema(Database database) {
  database.execute('''
    CREATE TABLE account_quota_window_snapshots (
      provider TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      source_version TEXT,
      bucket_key TEXT NOT NULL,
      limit_id TEXT,
      limit_name TEXT,
      window_slot TEXT NOT NULL,
      used_percent REAL NOT NULL,
      window_duration_mins INTEGER,
      resets_at_ms INTEGER,
      PRIMARY KEY (provider, observed_at_ms, bucket_key, window_slot)
    )
  ''');
}

void _createCaptureAttempts(Database database) {
  database.execute('''
    CREATE TABLE account_quota_capture_attempts (
      provider TEXT NOT NULL,
      observed_at_ms INTEGER NOT NULL,
      status TEXT NOT NULL,
      error_category TEXT
    )
  ''');
}

void _insertAttempt(Database database, DateTime observedAt, String status) {
  database.execute(
    "INSERT INTO account_quota_capture_attempts VALUES ('codex', ?, ?, ?)",
    [
      observedAt.millisecondsSinceEpoch,
      status,
      status == 'complete' ? null : 'rate_limits_by_limit_id_invalid',
    ],
  );
}

void _insertClaudeRow(
  Database database, {
  required DateTime observedAt,
  required double fiveHourUsed,
  required DateTime fiveHourResetsAt,
}) {
  database.execute(
    '''
      INSERT INTO quota_snapshots (
        provider, session_key, observed_at_ms,
        five_hour_used_percentage, five_hour_resets_at_ms,
        seven_day_used_percentage, seven_day_resets_at_ms
      ) VALUES ('claude', ?, ?, ?, ?, NULL, NULL)
    ''',
    [
      _sessionKey,
      observedAt.millisecondsSinceEpoch,
      fiveHourUsed,
      fiveHourResetsAt.millisecondsSinceEpoch,
    ],
  );
}

void _insertCodexWindow(
  Database database, {
  required DateTime observedAt,
  required double usedPercent,
  required DateTime resetsAt,
  String slot = 'primary',
}) {
  database.execute(
    '''
      INSERT INTO account_quota_window_snapshots (
        provider, observed_at_ms, bucket_key, window_slot,
        used_percent, window_duration_mins, resets_at_ms
      ) VALUES ('codex', ?, 'codex', ?, ?, 300, ?)
    ''',
    [
      observedAt.millisecondsSinceEpoch,
      slot,
      usedPercent,
      resetsAt.millisecondsSinceEpoch,
    ],
  );
}
