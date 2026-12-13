import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'codex_app_server_rate_limits_client.dart';
import 'sqlite_account_quota_window_store.dart';

typedef CodexRateLimitsRead = Future<CodexRateLimitsSnapshot> Function();

final class CaptureCodexRateLimitsCommand {
  CaptureCodexRateLimitsCommand({
    CodexRateLimitsRead? readRateLimits,
    DateTime Function()? clock,
  }) : _readRateLimits = readRateLimits,
       _clock = clock ?? _utcNow;

  final CodexRateLimitsRead? _readRateLimits;
  final DateTime Function() _clock;

  Future<CaptureCodexCommandResult> run(List<String> arguments) async {
    try {
      final options = _CaptureOptions.parse(arguments);
      final store = SqliteAccountQuotaWindowStore.open(options.databasePath);
      try {
        try {
          String? account;
          final snapshot =
              await (_readRateLimits?.call() ??
                  CodexAppServerRateLimitsClient().read(
                    onAccount: (user, workspace) {
                      account = store.identify(user, workspace);
                    },
                  ));
          store.saveSnapshot(snapshot, account: account);
          return CaptureCodexCommandResult.success(snapshot);
        } on CodexCaptureFailure catch (failure) {
          store.saveFailure(
            observedAt: _clock().toUtc(),
            sourceVersion: failure.sourceVersion,
            errorCategory: failure.category,
          );
          return CaptureCodexCommandResult.captureFailure(failure.category);
        }
      } finally {
        store.close();
      }
    } on FormatException {
      return const CaptureCodexCommandResult.invalidInput();
    } on FileSystemException {
      return const CaptureCodexCommandResult.persistenceFailure();
    } on SqliteException {
      return const CaptureCodexCommandResult.persistenceFailure();
    }
  }
}

final class CaptureCodexCommandResult {
  const CaptureCodexCommandResult._(this.exitCode, this.payload);

  CaptureCodexCommandResult.success(CodexRateLimitsSnapshot snapshot)
    : this._(0, {
        'accepted': true,
        'provider': 'codex',
        'persistedRows': snapshot.windows.length,
        'sourceVersion': snapshot.sourceVersion,
        'captureStatus': snapshot.captureStatus.name,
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

DateTime _utcNow() => DateTime.now().toUtc();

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
