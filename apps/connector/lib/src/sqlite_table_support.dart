import 'package:sqlite3/sqlite3.dart';

/// A connector database only holds the tables whose stores have been opened
/// against it, so every read has to ask before it queries.
bool tableExists(Database database, String tableName) {
  return database
      .select(
        '''
      SELECT 1
      FROM sqlite_master
      WHERE type = 'table' AND name = ?
      LIMIT 1
    ''',
        [tableName],
      )
      .isNotEmpty;
}

bool hasAccountKey(Database db, String table) => db.select(
  'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
  [table, 'account_key'],
).isNotEmpty;

void ensureAccountKey(Database db, String table) {
  if (!hasAccountKey(db, table)) {
    db.execute('ALTER TABLE $table ADD COLUMN account_key TEXT');
  }
}

String accountColumn(Database db, String table) =>
    hasAccountKey(db, table) ? 'account_key' : 'NULL';
