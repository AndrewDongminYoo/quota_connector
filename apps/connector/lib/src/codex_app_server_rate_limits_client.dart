import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:quota_core/quota_core.dart';

const _sourceVersion = '0.150.0';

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
  const CodexCaptureFailure(this.category);

  final String category;

  @override
  String toString() => category;
}

final class CodexAppServerRateLimitsClient {
  CodexAppServerRateLimitsClient({
    this.executable = 'codex',
    CodexProcessLauncher launcher = const SystemCodexProcessLauncher(),
    DateTime Function()? clock,
    this.timeouts = const CodexAppServerTimeouts(),
  }) : _launcher = launcher,
       _clock = clock ?? _utcNow;

  final String executable;
  final CodexProcessLauncher _launcher;
  final DateTime Function() _clock;
  final CodexAppServerTimeouts timeouts;

  Future<List<AccountQuotaWindowSnapshot>> read() async {
    await _verifyVersion();

    final CodexProcessHandle process;
    try {
      process = await _launcher.start(executable, const ['app-server']);
    } on ProcessException {
      throw const CodexCaptureFailure('app_server_start_failed');
    } on FileSystemException {
      throw const CodexCaptureFailure('app_server_start_failed');
    }

    final standardErrorDrain = process.stderr.drain<void>();
    final lineReader = _JsonLineReader(process.stdout);
    final messages = StreamIterator<Map<String, Object?>>(lineReader.messages);

    List<AccountQuotaWindowSnapshot>? windows;
    CodexCaptureFailure? operationFailure;
    try {
      _write(process, {
        'method': 'initialize',
        'id': 0,
        'params': {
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
        windows = CodexRateLimitsSnapshot.parse(
          resultMap,
          observedAt: observedAt,
          sourceVersion: _sourceVersion,
        ).windows;
      } on FormatException {
        throw const CodexCaptureFailure('codex_contract_invalid');
      }
    } on CodexCaptureFailure catch (failure) {
      operationFailure = failure;
    } on Object {
      operationFailure = const CodexCaptureFailure(
        'app_server_protocol_invalid',
      );
    }

    final gracefulShutdown = await _shutdown(process);
    await messages.cancel();
    await _drainBounded(lineReader.drained, timeouts.terminateGrace);
    await _drainBounded(standardErrorDrain, timeouts.terminateGrace);

    if (operationFailure != null) {
      throw operationFailure;
    }
    if (!gracefulShutdown) {
      throw const CodexCaptureFailure('app_server_shutdown_failed');
    }
    return windows!;
  }

  Future<void> _verifyVersion() async {
    final CodexProcessHandle process;
    try {
      process = await _launcher.start(executable, const ['--version']);
    } on ProcessException catch (error) {
      if (error.errorCode == 2) {
        throw const CodexCaptureFailure('codex_not_found');
      }
      throw const CodexCaptureFailure('codex_version_failed');
    } on FileSystemException {
      throw const CodexCaptureFailure('codex_version_failed');
    }

    final standardOutput = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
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
      if (match.group(1) != _sourceVersion) {
        throw const CodexCaptureFailure('codex_version_mismatch');
      }
    } on TimeoutException {
      await _stopTimedOutProcess(process);
      await _drainBounded(standardOutput, timeouts.terminateGrace);
      await _drainBounded(standardErrorDrain, timeouts.terminateGrace);
      throw const CodexCaptureFailure('codex_version_failed');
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
    var closeSucceeded = true;
    try {
      await process.closeStdin();
    } on Object {
      closeSucceeded = false;
    }

    if (await _exitsWithin(process, timeouts.gracefulShutdown)) {
      return closeSucceeded;
    }

    process.terminate();
    if (await _exitsWithin(process, timeouts.terminateGrace)) {
      return false;
    }

    process.forceKill();
    await _exitsWithin(process, timeouts.terminateGrace);
    return false;
  }

  Future<void> _stopTimedOutProcess(CodexProcessHandle process) async {
    process.terminate();
    if (await _exitsWithin(process, timeouts.terminateGrace)) {
      return;
    }
    process.forceKill();
    await _exitsWithin(process, timeouts.terminateGrace);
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

Future<void> _drainBounded(Future<void> drain, Duration timeout) async {
  try {
    await drain.timeout(timeout);
  } on Object {
    return;
  }
}

DateTime _utcNow() => DateTime.now().toUtc();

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
              .transform(const Utf8Decoder(allowMalformed: true))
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
