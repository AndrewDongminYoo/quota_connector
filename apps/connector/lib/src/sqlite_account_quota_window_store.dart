import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'installation_secret.dart';
import 'sqlite_table_support.dart';

const _snapshotTable = 'account_quota_window_snapshots';
const _attemptTable = 'account_quota_capture_attempts';

final class SqliteAccountQuotaWindowStore {
  SqliteAccountQuotaWindowStore._(this._database);

  final Database _database;

  static SqliteAccountQuotaWindowStore open(String databasePath) {
    File(databasePath).parent.createSync(recursive: true);
    final database = sqlite3.open(databasePath);
    try {
      database.execute('PRAGMA busy_timeout = 100');
      _migrate(database);
      return SqliteAccountQuotaWindowStore._(database);
    } on Object {
      database.close();
      rethrow;
    }
  }

  static void _migrate(Database database) {
    bool hasAccountPrimaryKey(String table) => database.select(
      'SELECT 1 FROM pragma_table_info(?) WHERE name = ? AND pk > 0',
      [table, 'account_key'],
    ).isNotEmpty;

    if (hasAccountPrimaryKey(_snapshotTable) &&
        hasAccountPrimaryKey(_attemptTable)) {
      return;
    }

    // Rebuild both tables under one writer lock. The partial unique indexes
    // keep the old duplicate check for NULL accounts, which the primary keys
    // would otherwise allow to repeat.
    database.execute('BEGIN IMMEDIATE');
    try {
      if (!hasAccountPrimaryKey(_snapshotTable)) {
        _rebuild(
          database,
          _snapshotTable,
          '''
      CREATE TABLE $_snapshotTable (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        source_version TEXT,
        account_key TEXT,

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
          account_key,
          bucket_key,
          window_slot
        ),

        CHECK (
          window_duration_mins IS NULL
          OR window_duration_mins > 0
        )
      );
      CREATE UNIQUE INDEX codex_unassigned_windows
        ON $_snapshotTable (provider, observed_at_ms, bucket_key, window_slot)
        WHERE account_key IS NULL;
    ''',
          'provider, observed_at_ms, source_version, bucket_key, limit_id, '
              'limit_name, window_slot, used_percent, window_duration_mins, '
              'resets_at_ms',
        );
      }
      if (!hasAccountPrimaryKey(_attemptTable)) {
        _rebuild(database, _attemptTable, '''
      CREATE TABLE $_attemptTable (
        provider TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        source_version TEXT,
        status TEXT NOT NULL
          CHECK (status IN ('complete', 'degraded', 'failed')),
        error_category TEXT,
        account_key TEXT,

        PRIMARY KEY (provider, observed_at_ms, account_key),

        CHECK (
          (status = 'complete' AND error_category IS NULL)
          OR (status IN ('degraded', 'failed') AND error_category IS NOT NULL)
        )
      );
      CREATE UNIQUE INDEX codex_unassigned_attempts
        ON $_attemptTable (provider, observed_at_ms) WHERE account_key IS NULL;
    ''', 'provider, observed_at_ms, source_version, status, error_category');
      }
      database.execute('COMMIT');
    } on Object {
      database.execute('ROLLBACK');
      rethrow;
    }
  }

  static void _rebuild(
    Database database,
    String table,
    String createSql,
    String columns,
  ) {
    final legacy = '${table}_legacy';
    final hasLegacy = tableExists(database, table);
    if (hasLegacy) {
      database.execute('ALTER TABLE $table RENAME TO $legacy');
    }
    database.execute(createSql);
    if (hasLegacy) {
      final account = accountColumn(database, legacy);
      database.execute('''
        INSERT INTO $table ($columns, account_key)
        SELECT $columns, $account FROM $legacy;
        DROP TABLE $legacy;
      ''');
    }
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
