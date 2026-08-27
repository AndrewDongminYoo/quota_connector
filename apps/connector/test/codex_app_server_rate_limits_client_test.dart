import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/codex_app_server_rate_limits_client.dart';
import 'package:quota_core/quota_core.dart';
import 'package:test/test.dart';

import 'support/fake_codex_process.dart';

const fastTimeouts = CodexAppServerTimeouts(
  version: Duration(milliseconds: 30),
  initialize: Duration(milliseconds: 30),
  rateLimitsRead: Duration(milliseconds: 30),
  gracefulShutdown: Duration(milliseconds: 10),
  terminateGrace: Duration(milliseconds: 10),
);

void main() {
  test(
    'verifies the version, completes the JSONL handshake, and normalizes',
    () async {
      final version = FakeCodexProcessHandle.version('codex-cli 0.150.0');
      final appServer = _respondingAppServer(_validResult());
      var clockCalls = 0;
      final launcher = FakeCodexProcessLauncher([version, appServer]);
      final client = CodexAppServerRateLimitsClient(
        executable: '/test/codex',
        launcher: launcher,
        clock: () {
          clockCalls += 1;
          return DateTime.parse('2026-08-27T04:00:00+04:00');
        },
        timeouts: fastTimeouts,
      );

      final windows = await client.read();

      expect(windows, hasLength(1));
      expect(windows.single.bucketKey, 'codex');
      expect(windows.single.limitId, 'codex');
      expect(windows.single.observedAt, DateTime.parse('2026-08-27T00:00:00Z'));
      expect(windows.single.sourceVersion, '0.150.0');
      expect(clockCalls, 1);
      expect(
        launcher.starts
            .map((start) => (start.executable, start.arguments.join(' ')))
            .toList(),
        [('/test/codex', '--version'), ('/test/codex', 'app-server')],
      );
      expect(appServer.receivedLines.map(jsonDecode).toList(), [
        {
          'method': 'initialize',
          'id': 0,
          'params': {
            'clientInfo': {
              'name': 'quota_connector',
              'title': 'Quota Connector',
              'version': '0.1.0',
            },
          },
        },
        {'method': 'initialized', 'params': <String, Object?>{}},
        {'method': 'account/rateLimits/read', 'id': 1},
      ]);
      expect(version.stderrListened, isTrue);
      expect(appServer.stderrListened, isTrue);
      expect(appServer.hasExited, isTrue);
    },
  );

  test('stops before App Server start when the version mismatches', () async {
    final version = FakeCodexProcessHandle.version('codex-cli 0.150.1');
    final launcher = FakeCodexProcessLauncher([version]);
    final client = _client(launcher);

    await _expectFailure(client.read(), 'codex_version_mismatch');

    expect(launcher.starts, hasLength(1));
    expect(launcher.starts.single.arguments, ['--version']);
  });

  test(
    'reports a missing Codex executable without exposing process text',
    () async {
      final launcher = FakeCodexProcessLauncher(
        const [],
        startError: ProcessException(
          'codex',
          ['--version'],
          'private shell message',
          2,
        ),
      );
      final client = _client(launcher);

      final failure = await _captureFailure(client.read());

      expect(failure.category, 'codex_not_found');
      expect(failure.toString(), isNot(contains('private shell message')));
    },
  );

  test('maps App Server start failure after a valid version', () async {
    final launcher = _SecondStartFailsLauncher(
      FakeCodexProcessHandle.version('codex-cli 0.150.0'),
    );
    final client = CodexAppServerRateLimitsClient(
      launcher: launcher,
      timeouts: fastTimeouts,
    );

    await _expectFailure(client.read(), 'app_server_start_failed');
  });

  test('rejects malformed JSON and cleans up the owned child', () async {
    final appServer = FakeCodexProcessHandle(
      onLine: (process, line) {
        if ((jsonDecode(line) as Map)['id'] == 0) {
          process.emitStdout('{\n');
        }
      },
      onCloseStdin: (process) => process.exit(0),
    );
    final client = _client(
      FakeCodexProcessLauncher([
        FakeCodexProcessHandle.version('codex-cli 0.150.0'),
        appServer,
      ]),
    );

    await _expectFailure(client.read(), 'app_server_protocol_invalid');

    expect(appServer.stdinClosed, isTrue);
    expect(appServer.hasExited, isTrue);
  });

  test('maps an initialize error to its stable category', () async {
    final appServer = _appServerForMessages((process, message) {
      if (message['id'] == 0) {
        process.emitJson({
          'id': 0,
          'error': {'message': 'private initialize detail'},
        });
      }
    });
    final client = _clientWithAppServer(appServer);

    final failure = await _captureFailure(client.read());

    expect(failure.category, 'app_server_initialize_failed');
    expect(failure.toString(), isNot(contains('private initialize detail')));
  });

  test('maps a rate-limit read error to its stable category', () async {
    final appServer = _appServerForMessages((process, message) {
      if (message['id'] == 0) {
        process.emitJson({'id': 0, 'result': <String, Object?>{}});
      } else if (message['id'] == 1) {
        process.emitStderr('private account stderr');
        process.emitJson({
          'id': 1,
          'error': {'message': 'private authentication message'},
        });
      }
    });
    final client = _clientWithAppServer(appServer);

    final failure = await _captureFailure(client.read());

    expect(failure.category, 'app_server_rate_limits_read_failed');
    expect(failure.toString(), isNot(contains('private')));
    expect(appServer.stderrListened, isTrue);
  });

  test(
    'maps a missing required rateLimits bucket to contract invalid',
    () async {
      final client = _clientWithAppServer(
        _respondingAppServer({'rateLimitsByLimitId': <String, Object?>{}}),
      );

      await _expectFailure(client.read(), 'codex_contract_invalid');
    },
  );

  test('times out initialize and leaves no owned child resident', () async {
    final appServer = FakeCodexProcessHandle(
      onCloseStdin: (process) => process.exit(0),
    );
    final client = _clientWithAppServer(appServer);

    await _expectFailure(client.read(), 'app_server_initialize_failed');

    expect(appServer.stdinClosed, isTrue);
    expect(appServer.hasExited, isTrue);
  });

  test(
    'times out rate-limit read and leaves no owned child resident',
    () async {
      final appServer = _appServerForMessages((process, message) {
        if (message['id'] == 0) {
          process.emitJson({'id': 0, 'result': <String, Object?>{}});
        }
      });
      final client = _clientWithAppServer(appServer);

      await _expectFailure(client.read(), 'app_server_rate_limits_read_failed');

      expect(appServer.stdinClosed, isTrue);
      expect(appServer.hasExited, isTrue);
    },
  );

  test('maps premature process exit to the active phase category', () async {
    final appServer = FakeCodexProcessHandle(
      onLine: (process, _) => process.exit(1),
    );
    final client = _clientWithAppServer(appServer);

    await _expectFailure(client.read(), 'app_server_initialize_failed');
  });

  test('force-kills a child that ignores EOF and terminate', () async {
    final appServer = _respondingAppServer(
      _validResult(),
      exitOnClose: false,
      terminateExits: false,
    );
    final client = _clientWithAppServer(appServer);

    await _expectFailure(client.read(), 'app_server_shutdown_failed');

    expect(appServer.stdinClosed, isTrue);
    expect(appServer.terminated, isTrue);
    expect(appServer.forceKilled, isTrue);
    expect(appServer.hasExited, isTrue);
  });

  test('bounds a version timeout and never starts the App Server', () async {
    final version = FakeCodexProcessHandle(terminateExits: false);
    final launcher = FakeCodexProcessLauncher([version]);
    final client = _client(launcher);

    await _expectFailure(client.read(), 'codex_version_failed');

    expect(launcher.starts, hasLength(1));
    expect(version.terminated, isTrue);
    expect(version.forceKilled, isTrue);
    expect(version.hasExited, isTrue);
  });
}

CodexAppServerRateLimitsClient _client(CodexProcessLauncher launcher) {
  return CodexAppServerRateLimitsClient(
    launcher: launcher,
    clock: () => DateTime.parse('2026-08-27T00:00:00Z'),
    timeouts: fastTimeouts,
  );
}

CodexAppServerRateLimitsClient _clientWithAppServer(
  FakeCodexProcessHandle appServer,
) {
  return _client(
    FakeCodexProcessLauncher([
      FakeCodexProcessHandle.version('codex-cli 0.150.0'),
      appServer,
    ]),
  );
}

FakeCodexProcessHandle _respondingAppServer(
  Map<String, Object?> result, {
  bool exitOnClose = true,
  bool terminateExits = true,
}) {
  return _appServerForMessages(
    (process, message) {
      if (message['id'] == 0) {
        process.emitJson({
          'method': 'account/rateLimits/updated',
          'params': {'ignored': true},
        });
        process.emitJson({'id': 0, 'result': <String, Object?>{}});
      } else if (message['id'] == 1) {
        process.emitJson({'id': 1, 'result': result});
      }
    },
    exitOnClose: exitOnClose,
    terminateExits: terminateExits,
  );
}

FakeCodexProcessHandle _appServerForMessages(
  void Function(FakeCodexProcessHandle process, Map<String, Object?> message)
  onMessage, {
  bool exitOnClose = true,
  bool terminateExits = true,
}) {
  return FakeCodexProcessHandle(
    onLine: (process, line) {
      onMessage(process, Map<String, Object?>.from(jsonDecode(line) as Map));
    },
    onCloseStdin: exitOnClose ? (process) => process.exit(0) : null,
    terminateExits: terminateExits,
  );
}

Map<String, Object?> _validResult() {
  return {
    'rateLimits': {
      'limitId': 'codex',
      'primary': {
        'usedPercent': 12,
        'windowDurationMins': 15,
        'resetsAt': 1787792400,
      },
      'secondary': null,
    },
    'rateLimitsByLimitId': {
      'codex': {
        'limitId': 'codex',
        'primary': {
          'usedPercent': 12,
          'windowDurationMins': 15,
          'resetsAt': 1787792400,
        },
        'secondary': null,
      },
    },
  };
}

Future<void> _expectFailure(
  Future<List<AccountQuotaWindowSnapshot>> future,
  String category,
) async {
  final failure = await _captureFailure(future);
  expect(failure.category, category);
}

Future<CodexCaptureFailure> _captureFailure(
  Future<List<AccountQuotaWindowSnapshot>> future,
) async {
  try {
    await future;
    fail('Expected CodexCaptureFailure.');
  } on CodexCaptureFailure catch (failure) {
    return failure;
  }
}

final class _SecondStartFailsLauncher implements CodexProcessLauncher {
  _SecondStartFailsLauncher(this.version);

  final FakeCodexProcessHandle version;
  var starts = 0;

  @override
  Future<CodexProcessHandle> start(
    String executable,
    List<String> arguments,
  ) async {
    starts += 1;
    if (starts == 1) {
      return version;
    }
    throw ProcessException(
      executable,
      arguments,
      'private App Server start detail',
      13,
    );
  }
}
