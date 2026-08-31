import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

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
    database.execute('''
      CREATE TABLE IF NOT EXISTS connector_metadata (
        key TEXT PRIMARY KEY,
        value BLOB NOT NULL
      )
    ''');
    return SqliteQuotaSnapshotStore._(
      database,
      _loadOrCreateInstallationSecret(database),
    );
  }

  DateTime? latestObservedAt() {
    final latest = _database.select('''
          SELECT MAX(observed_at_ms) AS latest
          FROM quota_snapshots
          WHERE provider = 'claude'
        ''').single['latest'];
    return latest is int
        ? DateTime.fromMillisecondsSinceEpoch(latest, isUtc: true)
        : null;
  }

  void save(ClaudeStatuslineSnapshot snapshot) {
    _database.execute(
      '''
        INSERT INTO quota_snapshots (
          provider,
          session_key,
          observed_at_ms,
          five_hour_used_percentage,
          five_hour_resets_at_ms,
          seven_day_used_percentage,
          seven_day_resets_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        snapshot.provider,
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

List<int> _loadOrCreateInstallationSecret(Database database) {
  const key = 'installation_secret_v1';
  final existing = database.select(
    'SELECT value FROM connector_metadata WHERE key = ?',
    [key],
  );
  if (existing.isNotEmpty) {
    return _secretFromRow(existing.single['value']);
  }

  final generated = Uint8List.fromList(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );
  database.execute(
    'INSERT OR IGNORE INTO connector_metadata (key, value) VALUES (?, ?)',
    [key, generated],
  );

  final stored = database.select(
    'SELECT value FROM connector_metadata WHERE key = ?',
    [key],
  );
  return _secretFromRow(stored.single['value']);
}

List<int> _secretFromRow(Object? value) {
  if (value is Uint8List && value.length == 32) {
    return List<int>.unmodifiable(value);
  }
  throw StateError('The installation secret is missing or invalid.');
}
