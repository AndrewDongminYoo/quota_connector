import 'dart:convert';
import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'sqlite_quota_snapshot_store.dart';

final class IngestClaudeStatuslineCommand {
  const IngestClaudeStatuslineCommand();

  /// The status line renders far more often than quota state changes, so the
  /// connector keeps one observation per interval. This matches the Codex
  /// capture cadence, which gives both providers the same row density.
  static const captureInterval = Duration(minutes: 5);

  Future<IngestCommandResult> run({
    required List<String> arguments,
    required String standardInput,
  }) async {
    try {
      final options = _IngestOptions.parse(arguments);
      final Object? decoded;
      try {
        decoded = jsonDecode(standardInput);
      } on FormatException {
        return const IngestCommandResult.malformedJson();
      }
      if (decoded is! Map) {
        throw const FormatException(
          'The Claude status-line input must be an object.',
        );
      }

      final store = SqliteQuotaSnapshotStore.open(options.databasePath);
      try {
        final snapshot = ClaudeStatuslineSnapshot.parse(
          Map<String, Object?>.from(decoded),
          observedAt: options.observedAt ?? DateTime.now().toUtc(),
          installationSecret: store.installationSecret,
        );
        final user = decoded['account_uuid'];
        final org = decoded['organization_uuid'];
        final account =
            user is String && user.isNotEmpty && org is String && org.isNotEmpty
            ? accountKey(store.installationSecret, 'claude', user, org)
            : null;
        final latest = store.latestObservedAt(account: account);
        if (latest != null &&
            snapshot.observedAt.difference(latest) < captureInterval) {
          return const IngestCommandResult.skipped();
        }
        store.save(snapshot, account: account);
      } finally {
        store.close();
      }

      return const IngestCommandResult.success();
    } on FormatException {
      return const IngestCommandResult.invalidInput();
    } on ArgumentError {
      return const IngestCommandResult.invalidInput();
    } on FileSystemException {
      return const IngestCommandResult.persistenceFailure();
    } on SqliteException {
      return const IngestCommandResult.persistenceFailure();
    }
  }
}

final class IngestCommandResult {
  const IngestCommandResult._(this.exitCode, this.payload);

  const IngestCommandResult.success()
    : this._(0, const {'accepted': true, 'provider': 'claude'});

  const IngestCommandResult.skipped()
    : this._(0, const {
        'accepted': true,
        'provider': 'claude',
        'skipped': true,
      });

  const IngestCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const IngestCommandResult.malformedJson()
    : this._(64, const {'accepted': false, 'error': 'malformed_json'});

  const IngestCommandResult.persistenceFailure()
    : this._(1, const {'accepted': false, 'error': 'persistence_failure'});

  final int exitCode;
  final Map<String, Object> payload;
}

final class _IngestOptions {
  const _IngestOptions({required this.databasePath, required this.observedAt});

  final String databasePath;
  final DateTime? observedAt;

  factory _IngestOptions.parse(List<String> arguments) {
    String? databasePath;
    DateTime? observedAt;

    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (argument == '--database') {
        if (databasePath != null || index + 1 >= arguments.length) {
          throw const FormatException('A single database path is required.');
        }
        databasePath = arguments[++index];
        continue;
      }
      if (argument == '--observed-at') {
        if (observedAt != null || index + 1 >= arguments.length) {
          throw const FormatException(
            'A single observation timestamp is allowed.',
          );
        }
        observedAt = DateTime.tryParse(arguments[++index])?.toUtc();
        if (observedAt == null) {
          throw const FormatException(
            'The observation timestamp must be ISO-8601.',
          );
        }
        continue;
      }
      throw const FormatException('Unknown connector argument.');
    }

    if (databasePath == null || databasePath.isEmpty) {
      throw const FormatException('The database path is required.');
    }
    if (File(databasePath).absolute.path != databasePath) {
      throw const FormatException('The database path must be absolute.');
    }

    return _IngestOptions(databasePath: databasePath, observedAt: observedAt);
  }
}
