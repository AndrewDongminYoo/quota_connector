import 'dart:async';
import 'dart:convert';

import 'package:quota_connector/src/codex_app_server_rate_limits_client.dart';

typedef FakeLineHandler = void Function(
  FakeCodexProcessHandle process,
  String line,
);

final class FakeCodexProcessLauncher implements CodexProcessLauncher {
  FakeCodexProcessLauncher(
    Iterable<FakeCodexProcessHandle> processes, {
    this.onStart,
    this.startError,
  }) : _processes = List.of(processes);

  final List<FakeCodexProcessHandle> _processes;
  final void Function()? onStart;
  final Object? startError;
  final List<({String executable, List<String> arguments})> starts = [];

  @override
  Future<CodexProcessHandle> start(
    String executable,
    List<String> arguments,
  ) async {
    onStart?.call();
    starts.add((executable: executable, arguments: List.of(arguments)));
    final error = startError;
    if (error != null) {
      throw error;
    }
    if (_processes.isEmpty) {
      throw StateError('No fake process is queued.');
    }
    return _processes.removeAt(0);
  }
}

final class FakeCodexProcessHandle implements CodexProcessHandle {
  FakeCodexProcessHandle({
    this.onLine,
    this.onCloseStdin,
    this.terminateExitError,
    this.terminateExits = true,
    this.forceKillExits = true,
  }) {
    _stderr.onListen = () {
      stderrListened = true;
    };
  }

  factory FakeCodexProcessHandle.version(String output, {int exitCode = 0}) {
    final process = FakeCodexProcessHandle();
    scheduleMicrotask(() {
      process.emitStdout('$output\n');
      process.exit(exitCode);
    });
    return process;
  }

  final FakeLineHandler? onLine;
  final void Function(FakeCodexProcessHandle process)? onCloseStdin;
  final Object? terminateExitError;
  final bool terminateExits;
  final bool forceKillExits;

  final StreamController<List<int>> _stdout = StreamController();
  final StreamController<List<int>> _stderr = StreamController();
  final Completer<int> _exitCode = Completer();
  final List<String> receivedLines = [];

  bool stdinClosed = false;
  bool terminated = false;
  bool forceKilled = false;
  bool stderrListened = false;

  bool get hasExited => _exitCode.isCompleted;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  void writeLine(String line) {
    if (stdinClosed) {
      throw StateError('stdin is closed');
    }
    receivedLines.add(line);
    onLine?.call(this, line);
  }

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
    onCloseStdin?.call(this);
  }

  @override
  bool terminate() {
    terminated = true;
    final error = terminateExitError;
    if (error != null) {
      _exitCode.completeError(error);
    } else if (terminateExits) {
      exit(-15);
    }
    return true;
  }

  @override
  bool forceKill() {
    forceKilled = true;
    if (forceKillExits) {
      exit(-9);
    }
    return true;
  }

  void emitJson(Map<String, Object?> message) {
    emitStdout('${jsonEncode(message)}\n');
  }

  void emitStdout(String value) {
    emitStdoutBytes(utf8.encode(value));
  }

  void emitStdoutBytes(List<int> value) {
    if (!_stdout.isClosed) {
      _stdout.add(value);
    }
  }

  void emitStderr(String value) {
    if (!_stderr.isClosed) {
      _stderr.add(utf8.encode(value));
    }
  }

  void exit(int code) {
    if (_exitCode.isCompleted) {
      return;
    }
    _exitCode.complete(code);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
  }
}
