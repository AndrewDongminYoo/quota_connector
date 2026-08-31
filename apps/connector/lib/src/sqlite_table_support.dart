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
