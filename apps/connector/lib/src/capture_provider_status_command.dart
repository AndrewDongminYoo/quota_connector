import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'provider_status_feed_client.dart';
import 'sqlite_provider_status_store.dart';

typedef ProviderStatusRead = Future<ProviderStatusPoll> Function(
  String provider,
);

/// Polls both providers' status feeds and records what each one said.
///
/// A failure on one provider does not prevent the other from being recorded,
/// and there is no retry inside a run: the next scheduled run is the retry,
/// and the failure is stored under its category so the pattern can be read.
final class CaptureProviderStatusCommand {
  CaptureProviderStatusCommand({
    ProviderStatusRead? readStatus,
    DateTime Function()? clock,
  }) : _readStatus = readStatus ?? ProviderStatusFeedClient().read,
       _clock = clock ?? _utcNow;

  final ProviderStatusRead _readStatus;
  final DateTime Function() _clock;

  Future<CaptureProviderStatusCommandResult> run(List<String> arguments) async {
    try {
      final options = _Options.parse(arguments);
      final store = SqliteProviderStatusStore.open(options.databasePath);
      try {
        final providers = <String, Map<String, Object?>>{};
        for (final provider in providerStatusFeeds.keys) {
          try {
            final poll = await _readStatus(provider);
            store.savePoll(poll);
            providers[provider] = {
              'status': poll.status.name,
              'error': poll.errorCategory,
            };
          } on ProviderStatusFailure catch (failure) {
            store.saveFailure(
              provider: provider,
              observedAt: _clock().toUtc(),
              errorCategory: failure.category,
            );
            providers[provider] = {
              'status': ProviderStatusPollStatus.failed.name,
              'error': failure.category,
            };
          }
        }
        final complete = providers.values.every(
          (entry) => entry['status'] == ProviderStatusPollStatus.complete.name,
        );
        return CaptureProviderStatusCommandResult._(complete ? 0 : 1, {
          'accepted': complete,
          'providers': providers,
        });
      } finally {
        store.close();
      }
    } on FormatException {
      return const CaptureProviderStatusCommandResult.invalidInput();
    } on FileSystemException {
      return const CaptureProviderStatusCommandResult.persistenceFailure();
    } on SqliteException {
      return const CaptureProviderStatusCommandResult.persistenceFailure();
    }
  }
}

final class CaptureProviderStatusCommandResult {
  const CaptureProviderStatusCommandResult._(this.exitCode, this.payload);

  const CaptureProviderStatusCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const CaptureProviderStatusCommandResult.persistenceFailure()
    : this._(1, const {'accepted': false, 'error': 'persistence_failed'});

  final int exitCode;
  final Map<String, Object?> payload;
}

DateTime _utcNow() => DateTime.now().toUtc();

final class _Options {
  const _Options(this.databasePath);

  final String databasePath;

  factory _Options.parse(List<String> arguments) {
    String? databasePath;
    var jsonRequested = false;

    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (argument == '--json') {
        if (jsonRequested) {
          throw const FormatException('The JSON flag may appear once.');
        }
        jsonRequested = true;
        continue;
      }
      if (argument == '--database') {
        if (databasePath != null || index + 1 >= arguments.length) {
          throw const FormatException('A single database path is allowed.');
        }
        databasePath = arguments[++index];
        continue;
      }
      throw const FormatException('Unknown capture argument.');
    }

    if (!jsonRequested) {
      throw const FormatException('The JSON output flag is required.');
    }
    if (databasePath == null || databasePath.isEmpty) {
      throw const FormatException('The database path is required.');
    }
    if (File(databasePath).absolute.path != databasePath) {
      throw const FormatException('The database path must be absolute.');
    }
    return _Options(databasePath);
  }
}
