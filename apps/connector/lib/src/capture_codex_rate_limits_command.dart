import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'codex_app_server_rate_limits_client.dart';
import 'sqlite_account_quota_window_store.dart';

typedef CodexRateLimitsRead =
    Future<List<AccountQuotaWindowSnapshot>> Function();

final class CaptureCodexRateLimitsCommand {
  CaptureCodexRateLimitsCommand({CodexRateLimitsRead? readRateLimits})
    : _readRateLimits = readRateLimits ?? CodexAppServerRateLimitsClient().read;

  final CodexRateLimitsRead _readRateLimits;

  Future<CaptureCodexCommandResult> run(List<String> arguments) async {
    try {
      final options = _CaptureOptions.parse(arguments);
      final windows = await _readRateLimits();
      final store = SqliteAccountQuotaWindowStore.open(options.databasePath);
      try {
        store.saveAll(windows);
      } finally {
        store.close();
      }
      return CaptureCodexCommandResult.success(windows.length);
    } on FormatException {
      return const CaptureCodexCommandResult.invalidInput();
    } on CodexCaptureFailure catch (failure) {
      return CaptureCodexCommandResult.captureFailure(failure.category);
    } on FileSystemException {
      return const CaptureCodexCommandResult.persistenceFailure();
    } on SqliteException {
      return const CaptureCodexCommandResult.persistenceFailure();
    }
  }
}

final class CaptureCodexCommandResult {
  const CaptureCodexCommandResult._(this.exitCode, this.payload);

  CaptureCodexCommandResult.success(int persistedRows)
    : this._(0, {
        'accepted': true,
        'provider': 'codex',
        'persistedRows': persistedRows,
        'sourceVersion': '0.150.0',
      });

  const CaptureCodexCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  CaptureCodexCommandResult.captureFailure(String category)
    : this._(1, {'accepted': false, 'error': category});

  const CaptureCodexCommandResult.persistenceFailure()
    : this._(1, const {'accepted': false, 'error': 'persistence_failed'});

  final int exitCode;
  final Map<String, Object> payload;
}

final class _CaptureOptions {
  const _CaptureOptions(this.databasePath);

  final String databasePath;

  factory _CaptureOptions.parse(List<String> arguments) {
    String? databasePath;

    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (argument != '--database' ||
          databasePath != null ||
          index + 1 >= arguments.length) {
        throw const FormatException('One database path is required.');
      }
      databasePath = arguments[++index];
    }

    if (databasePath == null || databasePath.isEmpty) {
      throw const FormatException('The database path is required.');
    }
    if (File(databasePath).absolute.path != databasePath) {
      throw const FormatException('The database path must be absolute.');
    }
    return _CaptureOptions(databasePath);
  }
}
