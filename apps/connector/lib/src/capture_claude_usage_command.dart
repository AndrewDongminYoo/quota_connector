import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'ingest_claude_statusline_command.dart';
import 'sqlite_claude_usage_attempt_store.dart';
import 'sqlite_quota_snapshot_store.dart';

typedef _Login = ({String user, String organization});
typedef _Result = ({int exitCode, Map<String, Object> payload});

/// Reads the quota of the current Claude login through the `/usage` report,
/// for the times when no interactive session feeds the status line.
final class CaptureClaudeUsageCommand {
  CaptureClaudeUsageCommand({
    this.executable = 'claude',
    this.timeout = const Duration(seconds: 60),
    this.terminateGrace = const Duration(seconds: 2),
    Map<String, String>? environment,
    DateTime Function()? clock,
  }) : _environment = _withAbsolutePaths(environment ?? Platform.environment),
       _clock = clock ?? DateTime.now;

  static const freshness = Duration(minutes: 30);

  /// Far above the size of one report, so that only a faulty child reaches it.
  static const outputLimitBytes = 1024 * 1024;

  /// A list of permitted names, because the environment of the caller can hold
  /// project paths, credentials and variables that select another identity or
  /// endpoint.
  static const _passedVariables = [
    'CLAUDE_CODE_CERT_STORE',
    'CLAUDE_CONFIG_DIR',
    'HOME',
    'HTTPS_PROXY',
    'HTTP_PROXY',
    'NODE_EXTRA_CA_CERTS',
    'NO_PROXY',
    'PATH',
    'USER',
    'http_proxy',
    'https_proxy',
    'no_proxy',
  ];

  final String executable;
  final Duration timeout;
  final Duration terminateGrace;
  final Map<String, String> _environment;
  final DateTime Function() _clock;

  /// The child runs in another directory, where a relative path would select a
  /// different login from the one that [_readLogin] reads.
  static Map<String, String> _withAbsolutePaths(
    Map<String, String> environment,
  ) => {
    ...environment,
    for (final name in ['CLAUDE_CONFIG_DIR', 'HOME'])
      if (environment[name] case final path? when path.isNotEmpty)
        name: Directory(path).absolute.path,
  };

  Future<_Result> run(List<String> arguments) async {
    if (arguments.length != 2 ||
        arguments.first != '--database' ||
        arguments.last.isEmpty ||
        File(arguments.last).absolute.path != arguments.last) {
      return _failure('invalid_input', exitCode: 64);
    }
    final login = _readLogin();
    if (login == null) return _failure('claude_login_missing');

    try {
      final store = SqliteQuotaSnapshotStore.open(arguments.last);
      try {
        return await _capture(store, login);
      } finally {
        store.close();
      }
    } on FileSystemException {
      return _failure('persistence_failed');
    } on SqliteException {
      return _failure('persistence_failed');
    } on StateError {
      // The stored installation secret is invalid.
      return _failure('persistence_failed');
    }
  }

  Future<_Result> _capture(SqliteQuotaSnapshotStore store, _Login login) async {
    final account = accountKey(
      store.installationSecret,
      'claude',
      login.user,
      login.organization,
    );
    // A time after the run would make the next 30-minute run find an
    // observation that is slightly too recent.
    final observedAt = _clock().toUtc();
    final latest = store.latestObservedAt(account: account);
    if (latest != null && observedAt.difference(latest) < freshness) {
      return _skipped;
    }

    String error;
    try {
      final output = await _runClaude();
      // The report does not name its account, so the login must hold still.
      if (_readLogin() != login) {
        throw const _CaptureFailure('claude_login_changed');
      }
      final stored = store.saveStatuslineObservation(
        _parse(output, observedAt, store.installationSecret),
        account: account,
        captureInterval: IngestClaudeStatuslineCommand.captureInterval,
        beforeCommit: (stored) => store.saveUsageAttempt(
          observedAt: observedAt,
          status: stored
              ? ClaudeUsageAttemptStatus.stored
              : ClaudeUsageAttemptStatus.skipped,
        ),
      );
      return stored ? _stored : _skipped;
    } on _CaptureFailure catch (failure) {
      error = failure.category;
    } on SqliteException {
      error = 'persistence_failed';
    }

    store.saveUsageAttempt(
      observedAt: observedAt,
      status: ClaudeUsageAttemptStatus.failed,
      errorCategory: error,
    );
    return _failure(error);
  }

  /// Reads the same file and fields as `claude_statusline_passthrough.cjs`, so
  /// both paths derive the same account key.
  _Login? _readLogin() {
    var directory = _environment['CLAUDE_CONFIG_DIR'] ?? '';
    if (directory.isEmpty) directory = _environment['HOME'] ?? '';
    if (directory.isEmpty) return null;
    try {
      final config = jsonDecode(
        File('$directory/.claude.json').readAsStringSync(),
      );
      if (config
          case {
            'oauthAccount': {
              'accountUuid': final String user,
              'organizationUuid': final String organization,
            },
          }
          when user.isNotEmpty && organization.isNotEmpty) {
        return (user: user, organization: organization);
      }
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<List<int>> _runClaude() async {
    final Process process;
    try {
      process = await Process.start(
        executable,
        const [
          '-p',
          '/usage',
          '--output-format',
          'stream-json',
          '--verbose',
          '--no-session-persistence',
          '--safe-mode',
          '--strict-mcp-config',
          '--tools',
          '',
        ],
        // A fixed directory, because Claude Code can record each working
        // directory in its configuration. The temporary directory follows
        // TMPDIR, which can be inside a project.
        workingDirectory: '/',
        environment: {
          for (final name in _passedVariables) name: ?_environment[name],
        },
        includeParentEnvironment: false,
      );
    } on ProcessException catch (error) {
      const noSuchFile = 2;
      throw _CaptureFailure(
        error.errorCode == noSuchFile
            ? 'claude_not_found'
            : 'claude_start_failed',
      );
    }

    process.stdin.close().ignore();
    final output = <int>[];
    final outputDone = Completer<void>();
    late final StreamSubscription<List<int>> standardOutput;
    standardOutput = process.stdout.listen(
      (chunk) {
        if (output.length + chunk.length > outputLimitBytes) {
          unawaited(standardOutput.cancel());
          outputDone.completeError(_malformed);
          return;
        }
        output.addAll(chunk);
      },
      onError: (_) =>
          outputDone.completeError(const _CaptureFailure('claude_failed')),
      onDone: outputDone.complete,
      cancelOnError: true,
    );
    final standardError = process.stderr.listen((_) {}, onError: (_) {});
    try {
      final exitCode = await outputDone.future
          .then((_) => process.exitCode)
          .timeout(timeout);
      if (exitCode != 0) throw const _CaptureFailure('claude_failed');
      return output;
    } on TimeoutException {
      await _stop(process);
      throw const _CaptureFailure('claude_timed_out');
    } on _CaptureFailure {
      // The child can still run after its output failed.
      await _stop(process);
      rethrow;
    } finally {
      // A descendant can keep a pipe open and hold this process alive.
      unawaited(standardOutput.cancel());
      unawaited(standardError.cancel());
    }
  }

  Future<void> _stop(Process process) async {
    for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigkill]) {
      process.kill(signal);
      try {
        await process.exitCode.timeout(terminateGrace);
        return;
      } on TimeoutException {
        continue;
      }
    }
  }
}

const _Result _stored = (
  exitCode: 0,
  payload: {'accepted': true, 'provider': 'claude'},
);
const _Result _skipped = (
  exitCode: 0,
  payload: {'accepted': true, 'provider': 'claude', 'skipped': true},
);

_Result _failure(String category, {int exitCode = 1}) =>
    (exitCode: exitCode, payload: {'accepted': false, 'error': category});

final class _CaptureFailure implements Exception {
  const _CaptureFailure(this.category);

  final String category;
}

const _malformed = _CaptureFailure('claude_output_malformed');
const _contractInvalid = _CaptureFailure('claude_usage_contract_invalid');

ClaudeStatuslineSnapshot _parse(
  List<int> output,
  DateTime observedAt,
  List<int> installationSecret,
) {
  final (:sessionId, :report) = _readMessages(output);
  final windows = _readWindows(report);
  try {
    return ClaudeStatuslineSnapshot.parse(
      {'session_id': sessionId, 'rate_limits': windows},
      observedAt: observedAt,
      installationSecret: installationSecret,
    );
  } on FormatException {
    throw _contractInvalid;
  }
}

/// Accepts the output of exactly one run, so that a report can only be stored
/// under the session that produced it.
({String sessionId, Object? report}) _readMessages(List<int> output) {
  String? sessionId;
  final reports = <Object?>[];
  var finished = false;
  try {
    for (final line in const LineSplitter().convert(utf8.decode(output))) {
      if (line.trim().isEmpty) continue;
      final message = jsonDecode(line);
      if (message is! Map || finished) throw _malformed;
      final id = message['session_id'];
      if (sessionId != null && id != null && id != sessionId) throw _malformed;
      switch (message['type']) {
        case 'system' when message['subtype'] == 'init':
          if (sessionId != null || id is! String || id.isEmpty) {
            throw _malformed;
          }
          sessionId = id;
        case 'assistant' when message['usage_report'] != null:
          if (sessionId == null) throw _malformed;
          reports.add(message['usage_report']);
        case 'result':
          finished = true;
      }
    }
  } on FormatException {
    throw _malformed;
  }
  if (sessionId == null || !finished) throw _malformed;
  if (reports.length > 1) throw _contractInvalid;
  return (sessionId: sessionId, report: reports.firstOrNull);
}

/// Converts the report to the status-line shape, so one parser validates both.
Map<String, Object?> _readWindows(Object? report) {
  if (report == null) {
    throw const _CaptureFailure('claude_usage_report_missing');
  }
  if (report is! Map) throw _contractInvalid;
  final rateLimits = report['rate_limits'];
  if (rateLimits is! Map?) throw _contractInvalid;
  final limits = rateLimits?['limits'];
  if (limits is! List?) throw _contractInvalid;
  if (limits == null || limits.isEmpty) {
    throw const _CaptureFailure('claude_usage_limits_unavailable');
  }

  final seen = <String>{};
  final windows = <String, Object?>{};
  for (final row in limits) {
    if (row is! Map) throw _contractInvalid;
    final window = switch (row['kind']) {
      'session' => 'five_hour',
      'weekly_all' => 'seven_day',
      _ => null,
    };
    if (window == null) continue;
    if (!seen.add(window)) throw _contractInvalid;
    final percent = row['percent'];
    final resetsAt = _epochSeconds(row['resets_at']);
    // The status line omits a window that has no reset. Storing one would hide
    // the next re-issue, because the reset reader needs a known boundary. An
    // invalid percentage still goes to the parser, which rejects it.
    if (resetsAt == null && percent is num && percent >= 0 && percent <= 100) {
      continue;
    }
    windows[window] = {'used_percentage': percent, 'resets_at': resetsAt};
  }
  if (windows.isEmpty) {
    throw const _CaptureFailure('claude_usage_windows_missing');
  }
  return windows;
}

/// Requires an offset, because Dart reads a time without one in the local zone.
final _timestamp = RegExp(
  r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?'
  r'(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)$',
);

/// The status line reports whole epoch seconds, and the weekly reset check
/// compares exact times. Rounding also absorbs a fraction just below the
/// boundary, where truncation would be one second off.
int? _epochSeconds(Object? value) {
  if (value == null) return null;
  final local = value is String ? _timestamp.firstMatch(value)?.group(1) : null;
  // Dart rolls an out-of-range field over to a different time, so the date and
  // time must survive a round trip.
  if (local == null ||
      !DateTime.parse('${local}Z').toIso8601String().startsWith(local)) {
    throw _contractInvalid;
  }
  final parsed = DateTime.parse(value as String);
  return (parsed.microsecondsSinceEpoch / Duration.microsecondsPerSecond)
      .round();
}
