import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'installation_secret.dart';
import 'sqlite_table_support.dart';

final class SqliteQuotaSnapshotStore {
  SqliteQuotaSnapshotStore._(this._database, this.installationSecret);

  final Database _database;
  final List<int> installationSecret;

  static SqliteQuotaSnapshotStore open(String databasePath) {
    File(databasePath).parent.createSync(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('PRAGMA busy_timeout = 100');
    database.execute('''
      CREATE TABLE IF NOT EXISTS quota_snapshots (
        id INTEGER PRIMARY KEY,
        provider TEXT NOT NULL,
        session_key TEXT NOT NULL,
        observed_at_ms INTEGER NOT NULL,
        five_hour_used_percentage REAL,
        five_hour_resets_at_ms INTEGER,
        seven_day_used_percentage REAL,
        seven_day_resets_at_ms INTEGER
      )
    ''');
    ensureAccountKey(database, 'quota_snapshots');
    return SqliteQuotaSnapshotStore._(
      database,
      loadOrCreateInstallationSecret(database),
    );
  }

  DateTime? latestObservedAt({String? account}) {
    final latest = _database
        .select(
          '''
          SELECT MAX(observed_at_ms) AS latest
          FROM quota_snapshots
          WHERE provider = 'claude' AND account_key IS ?
        ''',
          [account],
        )
        .single['latest'];
    return latest is int
        ? DateTime.fromMillisecondsSinceEpoch(latest, isUtc: true)
        : null;
  }

  void save(ClaudeStatuslineSnapshot snapshot, {String? account}) {
    _database.execute(
      '''
        INSERT INTO quota_snapshots (
          provider,
          account_key, session_key,
          observed_at_ms,
          five_hour_used_percentage,
          five_hour_resets_at_ms,
          seven_day_used_percentage,
          seven_day_resets_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        snapshot.provider,
        account,
        snapshot.sessionKey,
        snapshot.observedAt.millisecondsSinceEpoch,
        snapshot.fiveHour?.usedPercentage,
        _milliseconds(snapshot.fiveHour?.resetsAt),
        snapshot.sevenDay?.usedPercentage,
        _milliseconds(snapshot.sevenDay?.resetsAt),
      ],
    );
  }

  void close() {
    _database.close();
  }
}

int? _milliseconds(DateTime? value) => value?.millisecondsSinceEpoch;
