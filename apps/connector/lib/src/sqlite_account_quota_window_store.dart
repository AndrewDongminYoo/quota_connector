import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'installation_secret.dart';
import 'sqlite_table_support.dart';

final class SqliteAccountQuotaWindowStore {
  SqliteAccountQuotaWindowStore._(this._database);

  final Database _database;

  static SqliteAccountQuotaWindowStore open(String databasePath) {
    File(databasePath).parent.createSync(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('PRAGMA busy_timeout = 100');
    database.execute('''
      CREATE TABLE IF NOT EXISTS account_quota_window_snapshots (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        source_version TEXT,

        bucket_key TEXT NOT NULL,
        limit_id TEXT,
        limit_name TEXT,

        window_slot TEXT NOT NULL
          CHECK (window_slot IN ('primary', 'secondary')),

        used_percent REAL NOT NULL,
        window_duration_mins INTEGER,
        resets_at_ms INTEGER,

        PRIMARY KEY (
          provider,
          observed_at_ms,
          bucket_key,
          window_slot
        ),

        CHECK (
          window_duration_mins IS NULL
          OR window_duration_mins > 0
        )
      )
    ''');
    database.execute('''
      CREATE TABLE IF NOT EXISTS account_quota_capture_attempts (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        source_version TEXT,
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
    ensureAccountKey(database, 'account_quota_capture_attempts');
    ensureAccountKey(database, 'account_quota_window_snapshots');
    return SqliteAccountQuotaWindowStore._(database);
  }

  String identify(String user, String? workspace) => accountKey(
    loadOrCreateInstallationSecret(_database),
    'codex',
    user,
    workspace,
  );

  void saveSnapshot(CodexRateLimitsSnapshot snapshot, {String? account}) {
    _save(
      observedAt: snapshot.observedAt,
      sourceVersion: snapshot.sourceVersion,
      status: snapshot.captureStatus,
      errorCategory: snapshot.errorCategory,
      account: account,
      snapshots: snapshot.windows,
    );
  }

  void saveFailure({
    required DateTime observedAt,
    required String? sourceVersion,
    required String errorCategory,
  }) {
    _save(
      observedAt: observedAt,
      sourceVersion: sourceVersion,
      status: CodexRateLimitsCaptureStatus.failed,
      errorCategory: errorCategory,
      snapshots: const [],
    );
  }

  void _save({
    String? account,
    required DateTime observedAt,
    required String? sourceVersion,
    required CodexRateLimitsCaptureStatus status,
    required String? errorCategory,
    required Iterable<AccountQuotaWindowSnapshot> snapshots,
  }) {
    if ((status == CodexRateLimitsCaptureStatus.complete) !=
        (errorCategory == null)) {
      throw ArgumentError.value(
        errorCategory,
        'errorCategory',
        'must be null only for complete captures',
      );
    }
    _database.execute('BEGIN');
    try {
      _database.execute(
        '''
          INSERT INTO account_quota_capture_attempts (
            provider,
            observed_at_ms,
            source_version,
            status,
            error_category, account_key
          ) VALUES (?, ?, ?, ?, ?, ?)
        ''',
        [
          'codex',
          observedAt.toUtc().millisecondsSinceEpoch,
          sourceVersion,
          status.name,
          errorCategory,
          account,
        ],
      );
      for (final snapshot in snapshots) {
        _database.execute(
          '''
            INSERT INTO account_quota_window_snapshots (
              provider,
              observed_at_ms,
              source_version,
              bucket_key,
              limit_id,
              limit_name,
              window_slot,
              used_percent,
              window_duration_mins,
              resets_at_ms, account_key
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ''',
          [
            snapshot.provider,
            snapshot.observedAt.millisecondsSinceEpoch,
            snapshot.sourceVersion,
            snapshot.bucketKey,
            snapshot.limitId,
            snapshot.limitName,
            snapshot.windowSlot.name,
            snapshot.usedPercent,
            snapshot.windowDurationMins,
            snapshot.resetsAt?.millisecondsSinceEpoch,
            account,
          ],
        );
      }
      _database.execute('COMMIT');
    } on Object {
      _database.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() {
    _database.close();
  }
}
