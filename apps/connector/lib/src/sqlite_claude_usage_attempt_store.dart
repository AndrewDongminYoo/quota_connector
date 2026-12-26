import 'package:sqlite3/sqlite3.dart';

enum ClaudeUsageAttemptStatus { stored, skipped, failed }

/// Only the usage capture creates this table, so a database that has never run
/// it keeps its schema. The caller owns the connection, so that the attempt can
/// join the transaction that stores its quota.
void saveClaudeUsageAttempt(
  Database database, {
  required DateTime observedAt,
  required ClaudeUsageAttemptStatus status,
  required String? errorCategory,
}) {
  database.execute('''
      CREATE TABLE IF NOT EXISTS claude_usage_capture_attempts (
        id INTEGER PRIMARY KEY,
        observed_at_ms INTEGER NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('stored', 'skipped', 'failed')),
        error_category TEXT,
        CHECK ((status = 'failed') = (error_category IS NOT NULL))
      )
    ''');
  database.execute(
    '''
        INSERT INTO claude_usage_capture_attempts (
          observed_at_ms, status, error_category
        ) VALUES (?, ?, ?)
      ''',
    [observedAt.millisecondsSinceEpoch, status.name, errorCategory],
  );
}
