import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:quota_core/quota_core.dart';

typedef CodexExecutableResolver = String Function(String executable);

abstract interface class CodexProcessLauncher {
  Future<CodexProcessHandle> start(String executable, List<String> arguments);
}

abstract interface class CodexProcessHandle {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;

  void writeLine(String line);
  Future<void> closeStdin();
  bool terminate();
  bool forceKill();
}

final class SystemCodexProcessLauncher implements CodexProcessLauncher {
  const SystemCodexProcessLauncher();

  @override
  Future<CodexProcessHandle> start(
    String executable,
    List<String> arguments,
  ) async {
    final process = await Process.start(executable, arguments);
    return _SystemCodexProcessHandle(process);
  }
}

final class CodexAppServerTimeouts {
  const CodexAppServerTimeouts({
    this.version = const Duration(seconds: 5),
    this.initialize = const Duration(seconds: 10),
    this.rateLimitsRead = const Duration(seconds: 30),
    this.gracefulShutdown = const Duration(seconds: 2),
    this.terminateGrace = const Duration(seconds: 2),
  });

  final Duration version;
  final Duration initialize;
  final Duration rateLimitsRead;
  final Duration gracefulShutdown;
  final Duration terminateGrace;
}

final class CodexCaptureFailure implements Exception {
  const CodexCaptureFailure(this.category, {this.sourceVersion});

  final String category;
  final String? sourceVersion;

  CodexCaptureFailure withSourceVersion(String sourceVersion) {
    return this.sourceVersion == null
        ? CodexCaptureFailure(category, sourceVersion: sourceVersion)
        : this;
  }

  @override
  String toString() => category;
}

final class CodexAppServerRateLimitsClient {
  CodexAppServerRateLimitsClient({
    this.executable = 'codex',
    CodexProcessLauncher launcher = const SystemCodexProcessLauncher(),
    CodexExecutableResolver? executableResolver,
    DateTime Function()? clock,
    this.timeouts = const CodexAppServerTimeouts(),
  }) : _launcher = launcher,
       _executableResolver = executableResolver ?? _resolveExecutable,
       _clock = clock ?? _utcNow;

  final String executable;
  final CodexProcessLauncher _launcher;
  final CodexExecutableResolver _executableResolver;
  final DateTime Function() _clock;
  final CodexAppServerTimeouts timeouts;

  Future<CodexRateLimitsSnapshot> read({
    void Function(String, String?)? onAccount,
  }) async {
    final String resolvedExecutable;
    try {
      resolvedExecutable = _executableResolver(executable);
    } on FileSystemException {
      throw const CodexCaptureFailure('codex_not_found');
    }
    final sourceVersion = await _verifyVersion(resolvedExecutable);

    final CodexProcessHandle process;
    try {
      process = await _launcher.start(resolvedExecutable, const ['app-server']);
    } on ProcessException {
      throw CodexCaptureFailure(
        'app_server_start_failed',
        sourceVersion: sourceVersion,
      );
    } on FileSystemException {
      throw CodexCaptureFailure(
        'app_server_start_failed',
        sourceVersion: sourceVersion,
      );
    }

    final standardErrorDrain = process.stderr.drain<void>();
    final lineReader = _JsonLineReader(process.stdout);
    final messages = StreamIterator<Map<String, Object?>>(lineReader.messages);

    CodexRateLimitsSnapshot? snapshot;
    CodexCaptureFailure? operationFailure;
    try {
      _write(process, {
        'method': 'initialize',
        'id': 0,
        'params': {
          if (onAccount != null) 'capabilities': {'experimentalApi': true},
          'clientInfo': {
            'name': 'quota_connector',
            'title': 'Quota Connector',
            'version': '0.1.0',
          },
        },
      }, failureCategory: 'app_server_initialize_failed');
      await _waitForResponse(
        messages,
        expectedId: 0,
        timeout: timeouts.initialize,
        phaseFailureCategory: 'app_server_initialize_failed',
      );

      _write(process, {
        'method': 'initialized',
        'params': <String, Object?>{},
      }, failureCategory: 'app_server_rate_limits_read_failed');
      _write(process, {
        'method': 'account/rateLimits/read',
        'id': 1,
      }, failureCategory: 'app_server_rate_limits_read_failed');
      final result = await _waitForResponse(
        messages,
        expectedId: 1,
        timeout: timeouts.rateLimitsRead,
        phaseFailureCategory: 'app_server_rate_limits_read_failed',
      );
      final resultMap = _resultMap(result);
      final observedAt = _clock().toUtc();
      try {
        snapshot = CodexRateLimitsSnapshot.parse(
          resultMap,
          observedAt: observedAt,
          sourceVersion: sourceVersion,
        );
      } on FormatException {
        throw const CodexCaptureFailure('codex_contract_invalid');
      }
      if (onAccount != null) {
        try {
          _write(process, {
            'method': 'account/read',
            'id': 2,
            'params': {'refreshToken': false},
          }, failureCategory: 'app_server_account_read_failed');
          final identity = _resultMap(
            await _waitForResponse(
              messages,
              expectedId: 2,
              timeout: const Duration(seconds: 2),
              phaseFailureCategory: 'app_server_account_read_failed',
            ),
          );
          final account = identity['account'];
          if (account is Map && account['type'] == 'chatgpt') {
            final user = identity['userId'] ?? account['email'];
            final routing = identity['workspaceRouting'];
            final routedId = routing is Map
                ? routing['chatgptAccountId']
                : null;
            final reportedId = resultMap['accountId'];
            final workspace = reportedId ?? routedId;
            final mismatch =
                reportedId != null &&
                routedId != null &&
                reportedId != routedId;
            if (!mismatch &&
                user is String &&
                user.isNotEmpty &&
                workspace is String &&
                workspace.isNotEmpty) {
              onAccount(user, workspace);
            }
          }
        } on CodexCaptureFailure {
          // Older servers can omit account metadata without invalidating usage.
        }
      }
    } on CodexCaptureFailure catch (failure) {
      operationFailure = failure.withSourceVersion(sourceVersion);
    } on Object {
      operationFailure = const CodexCaptureFailure(
        'app_server_protocol_invalid',
      );
    }

    final shutdownSucceeded = await _shutdown(process);
    await messages.cancel();
    await _drainBounded(lineReader.drained, timeouts.terminateGrace);
    await _drainBounded(standardErrorDrain, timeouts.terminateGrace);

    if (!shutdownSucceeded) {
      throw CodexCaptureFailure(
        'app_server_shutdown_failed',
        sourceVersion: sourceVersion,
      );
    }
    if (operationFailure != null) {
      throw operationFailure;
    }
    return snapshot!;
  }

  Future<String> _verifyVersion(String resolvedExecutable) async {
    final version =
        await _probeVersion(resolvedExecutable) ??
        await _probeVersion(resolvedExecutable);
    if (version == null) {
      throw const CodexCaptureFailure('codex_version_timed_out');
    }
    return version;
  }

  /// Returns null when the probe timed out and its child process has exited.
  ///
  /// A timed-out child without a confirmed exit throws instead, so that a second
  /// probe never runs beside it.
  Future<String?> _probeVersion(String resolvedExecutable) async {
    final CodexProcessHandle process;
    try {
      process = await _launcher.start(resolvedExecutable, const ['--version']);
    } on ProcessException catch (error) {
      if (error.errorCode == 2) {
        throw const CodexCaptureFailure('codex_not_found');
      }
      throw const CodexCaptureFailure('codex_version_failed');
    } on FileSystemException {
      throw const CodexCaptureFailure('codex_version_failed');
    }

    final standardOutput = process.stdout.transform(const Utf8Decoder()).join();
    final standardErrorDrain = process.stderr.drain<void>();

    try {
      await process.closeStdin();
      final values = await Future.wait<Object>([
        process.exitCode,
        standardOutput,
      ]).timeout(timeouts.version);
      final exitCode = values[0] as int;
      final versionOutput = (values[1] as String).trim();
      await _drainBounded(standardErrorDrain, timeouts.terminateGrace);

      if (exitCode != 0) {
        throw const CodexCaptureFailure('codex_version_failed');
      }
      final match = RegExp(r'^codex-cli (\S+)$').firstMatch(versionOutput);
      if (match == null) {
        throw const CodexCaptureFailure('codex_version_failed');
      }
      return match.group(1)!;
    } on TimeoutException {
      final exited = await _stopTimedOutProcess(process);
      await _drainBounded(standardOutput, timeouts.terminateGrace);
      await _drainBounded(standardErrorDrain, timeouts.terminateGrace);
      if (!exited) {
        throw const CodexCaptureFailure('codex_version_timed_out');
      }
      return null;
    } on CodexCaptureFailure {
      rethrow;
    } on Object {
      await _stopTimedOutProcess(process);
      await _drainBounded(standardOutput, timeouts.terminateGrace);
      await _drainBounded(standardErrorDrain, timeouts.terminateGrace);
      throw const CodexCaptureFailure('codex_version_failed');
    }
  }

  Future<bool> _shutdown(CodexProcessHandle process) async {
    try {
      await process.closeStdin();
    } on Object {
      // Continue with owned-child exit and escalation checks.
    }

    if (await _exitsWithin(process, timeouts.gracefulShutdown)) {
      return true;
    }

    process.terminate();
    if (await _exitsWithin(process, timeouts.terminateGrace)) {
      return true;
    }

    process.forceKill();
    await _exitsWithin(process, timeouts.terminateGrace);
    return false;
  }

  /// Returns whether the exit is confirmed by a normally completed exit code.
  Future<bool> _stopTimedOutProcess(CodexProcessHandle process) async {
    process.terminate();
    if (await _exitConfirmedWithin(process, timeouts.terminateGrace)) {
      return true;
    }
    process.forceKill();
    return _exitConfirmedWithin(process, timeouts.terminateGrace);
  }
}

Future<Object?> _waitForResponse(
  StreamIterator<Map<String, Object?>> messages, {
  required Object expectedId,
  required Duration timeout,
  required String phaseFailureCategory,
}) async {
  try {
    return await _findResponse(
      messages,
      expectedId: expectedId,
      phaseFailureCategory: phaseFailureCategory,
    ).timeout(timeout);
  } on TimeoutException {
    throw CodexCaptureFailure(phaseFailureCategory);
  } on CodexCaptureFailure {
    rethrow;
  } on Object {
    throw const CodexCaptureFailure('app_server_protocol_invalid');
  }
}

Future<Object?> _findResponse(
  StreamIterator<Map<String, Object?>> messages, {
  required Object expectedId,
  required String phaseFailureCategory,
}) async {
  while (await messages.moveNext()) {
    final message = messages.current;
    if (!message.containsKey('id')) {
      continue;
    }
    if (message['id'] != expectedId) {
      throw const CodexCaptureFailure('app_server_protocol_invalid');
    }
    if (message.containsKey('error')) {
      throw CodexCaptureFailure(phaseFailureCategory);
    }
    if (!message.containsKey('result')) {
      throw const CodexCaptureFailure('app_server_protocol_invalid');
    }
    return message['result'];
  }
  throw CodexCaptureFailure(phaseFailureCategory);
}

void _write(
  CodexProcessHandle process,
  Map<String, Object?> message, {
  required String failureCategory,
}) {
  try {
    process.writeLine(jsonEncode(message));
  } on Object {
    throw CodexCaptureFailure(failureCategory);
  }
}

Map<String, Object?> _resultMap(Object? result) {
  if (result is! Map) {
    throw const CodexCaptureFailure('app_server_protocol_invalid');
  }
  try {
    return Map<String, Object?>.from(result);
  } on TypeError {
    throw const CodexCaptureFailure('app_server_protocol_invalid');
  }
}

Future<bool> _exitsWithin(CodexProcessHandle process, Duration timeout) async {
  try {
    await process.exitCode.timeout(timeout);
    return true;
  } on TimeoutException {
    return false;
  } on Object {
    return true;
  }
}

/// Unlike [_exitsWithin], treats an exit code error as an unconfirmed exit.
Future<bool> _exitConfirmedWithin(
  CodexProcessHandle process,
  Duration timeout,
) async {
  try {
    await process.exitCode.timeout(timeout);
    return true;
  } on Object {
    return false;
  }
}

Future<void> _drainBounded(Future<void> drain, Duration timeout) async {
  try {
    await drain.timeout(timeout);
  } on Object {
    return;
  }
}

DateTime _utcNow() => DateTime.now().toUtc();

String _resolveExecutable(String executable) {
  final isAbsolute =
      executable.startsWith(Platform.pathSeparator) ||
      (Platform.isWindows && RegExp(r'^[A-Za-z]:[\\/]').hasMatch(executable));
  if (isAbsolute || executable.contains('/') || executable.contains('\\')) {
    return File(executable).absolute.resolveSymbolicLinksSync();
  }

  final searchPath = Platform.environment['PATH'];
  if (searchPath == null || searchPath.isEmpty) {
    throw FileSystemException('Executable search path is unavailable.');
  }
  final separator = Platform.isWindows ? ';' : ':';
  for (final directoryPath in searchPath.split(separator)) {
    final directory = directoryPath.isEmpty
        ? Directory.current.path
        : directoryPath;
    final candidate = File('$directory${Platform.pathSeparator}$executable');
    if (candidate.existsSync()) {
      return candidate.resolveSymbolicLinksSync();
    }
  }
  throw FileSystemException('Executable was not found.');
}

final class _JsonLineReader {
  _JsonLineReader(Stream<List<int>> source) {
    drained = _drain(source);
  }

  final StreamController<Map<String, Object?>> _messages = StreamController();
  late final Future<void> drained;

  Stream<Map<String, Object?>> get messages => _messages.stream;

  Future<void> _drain(Stream<List<int>> source) async {
    var protocolInvalid = false;
    try {
      await for (final line
          in source
              .transform(const Utf8Decoder())
              .transform(const LineSplitter())) {
        if (protocolInvalid || line.isEmpty) {
          continue;
        }
        try {
          final decoded = jsonDecode(line);
          if (decoded is! Map) {
            throw const FormatException('App Server message must be an object');
          }
          _messages.add(Map<String, Object?>.from(decoded));
        } on Object {
          protocolInvalid = true;
          _messages.addError(
            const FormatException('Invalid App Server JSONL message'),
          );
        }
      }
    } on Object {
      if (!protocolInvalid) {
        _messages.addError(
          const FormatException('Invalid App Server output stream'),
        );
      }
    } finally {
      await _messages.close();
    }
  }
}

final class _SystemCodexProcessHandle implements CodexProcessHandle {
  const _SystemCodexProcessHandle(this._process);

  final Process _process;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void writeLine(String line) {
    _process.stdin.writeln(line);
  }

  @override
  Future<void> closeStdin() {
    return _process.stdin.close();
  }

  @override
  bool terminate() {
    return _process.kill(ProcessSignal.sigterm);
  }

  @override
  bool forceKill() {
    return _process.kill(ProcessSignal.sigkill);
  }
}
