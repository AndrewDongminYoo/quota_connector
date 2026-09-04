import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'provider_status_feed_client.dart';

/// The provider status tables, alongside the quota tables in the same file.
///
/// `complete` holds exactly when `error_category` is null. The invariant is
/// enforced here, in the `CHECK` constraint, and in the client-state reader,
/// exactly as it is for Codex captures.
final class SqliteProviderStatusStore {
  SqliteProviderStatusStore._(this._database);

  final Database _database;

  static SqliteProviderStatusStore open(String databasePath) {
    File(databasePath).parent.createSync(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('PRAGMA busy_timeout = 100');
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
    return SqliteProviderStatusStore._(database);
  }

  void savePoll(ProviderStatusPoll poll) {
    _save(
      provider: poll.provider,
      observedAt: poll.observedAt,
      status: poll.status,
      errorCategory: poll.errorCategory,
      components: poll.components,
    );
  }

  void saveFailure({
    required String provider,
    required DateTime observedAt,
    required String errorCategory,
  }) {
    _save(
      provider: provider,
      observedAt: observedAt,
      status: ProviderStatusPollStatus.failed,
      errorCategory: errorCategory,
      components: const [],
    );
  }

  void _save({
    required String provider,
    required DateTime observedAt,
    required ProviderStatusPollStatus status,
    required String? errorCategory,
    required List<ProviderStatusComponent> components,
  }) {
    if ((status == ProviderStatusPollStatus.complete) !=
        (errorCategory == null)) {
      throw ArgumentError.value(
        errorCategory,
        'errorCategory',
        'must be null only for complete polls',
      );
    }
    final observedAtMs = observedAt.toUtc().millisecondsSinceEpoch;
    _database.execute('BEGIN');
    try {
      _database.execute(
        '''
          INSERT INTO provider_status_poll_attempts (
            provider, observed_at_ms, status, error_category
          ) VALUES (?, ?, ?, ?)
        ''',
        [provider, observedAtMs, status.name, errorCategory],
      );
      for (final component in components) {
        _database.execute(
          '''
            INSERT INTO provider_status_component_snapshots (
              provider, observed_at_ms, component_name, component_status
            ) VALUES (?, ?, ?, ?)
          ''',
          [provider, observedAtMs, component.name, component.status],
        );
      }
      _database.execute('COMMIT');
    } catch (_) {
      _database.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() => _database.close();
}
