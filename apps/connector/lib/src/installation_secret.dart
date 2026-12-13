import 'dart:math';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

List<int> loadOrCreateInstallationSecret(Database database) {
  database.execute('''
      CREATE TABLE IF NOT EXISTS connector_metadata (
        key TEXT PRIMARY KEY,
        value BLOB NOT NULL
      )
    ''');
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
