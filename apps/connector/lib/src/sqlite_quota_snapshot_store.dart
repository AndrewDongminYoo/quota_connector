import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'installation_secret.dart';
import 'sqlite_claude_usage_attempt_store.dart';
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
    database.execute('''
      CREATE TABLE IF NOT EXISTS claude_session_accounts (
        session_key TEXT PRIMARY KEY NOT NULL,
        account_key TEXT
      );
      CREATE INDEX IF NOT EXISTS quota_snapshots_session
        ON quota_snapshots (provider, session_key);
    ''');
    return SqliteQuotaSnapshotStore._(
      database,
      loadOrCreateInstallationSecret(database),
    );
  }

  /// Binds even throttled sessions so a later login cannot claim them.
  /// An event without quota windows is bound but not stored, so it cannot
  /// consume the capture interval.
  /// [beforeCommit] runs in the same transaction, so a write that it makes
  /// succeeds or fails together with the observation.
  bool saveStatuslineObservation(
    ClaudeStatuslineSnapshot snapshot, {
    required String? account,
    required Duration captureInterval,
    void Function(bool stored)? beforeCommit,
  }) {
    _database.execute('BEGIN IMMEDIATE');
    try {
      final matches =
          !_hasResetOfAnotherAccount(snapshot, account) &&
          _sessionMatchesAccount(snapshot.sessionKey, account);
      final latest = matches ? latestObservedAt(account: account) : null;
      final eligible =
          matches &&
          (snapshot.fiveHour != null || snapshot.sevenDay != null) &&
          (latest == null ||
              snapshot.observedAt.difference(latest) >= captureInterval);
      if (eligible) {
        save(snapshot, account: account);
      }
      beforeCommit?.call(eligible);
      _database.execute('COMMIT');
      return eligible;
    } on Object {
      _database.execute('ROLLBACK');
      rethrow;
    }
  }

  void saveUsageAttempt({
    required DateTime observedAt,
    required ClaudeUsageAttemptStatus status,
    String? errorCategory,
  }) => saveClaudeUsageAttempt(
    _database,
    observedAt: observedAt,
    status: status,
    errorCategory: errorCategory,
  );

  /// The login metadata and the quota come from different sources, so a login
  /// switch can pair one account with the quota of another.
  /// The weekly reset recurs at the same time every seven days per account,
  /// which exposes such a pair even after the stored resets have passed.
  /// The most frequent reset represents an account, so a few mismatched rows
  /// stored earlier cannot redefine it.
  /// Another account owns a reset only after repeated observations; otherwise
  /// one swapped pair of rows would make both accounts reject their own quota.
  bool _hasResetOfAnotherAccount(
    ClaudeStatuslineSnapshot snapshot,
    String? account,
  ) {
    final resetsAt = _milliseconds(snapshot.sevenDay?.resetsAt);
    if (account == null || resetsAt == null) return false;
    final week = const Duration(days: 7).inMilliseconds;
    final reset = resetsAt % week;
    final since = snapshot.observedAt.subtract(const Duration(days: 28));

    final rows = _database.select(
      '''
      SELECT account_key, seven_day_resets_at_ms % ? AS reset, COUNT(*) AS observations
      FROM quota_snapshots
      WHERE provider = 'claude'
        AND account_key IS NOT NULL
        AND seven_day_resets_at_ms IS NOT NULL
        AND observed_at_ms >= ?
      GROUP BY account_key, reset
      ORDER BY observations DESC, MAX(observed_at_ms) DESC
      ''',
      [week, since.millisecondsSinceEpoch],
    );
    final resets = <String, ({int reset, int observations})>{};
    for (final row in rows) {
      resets.putIfAbsent(
        row['account_key'] as String,
        () => (
          reset: row['reset'] as int,
          observations: row['observations'] as int,
        ),
      );
    }
    final own = resets.remove(account);
    // A new account passes, because it can share a reset time with a known one
    // and rejecting it would keep its quota out permanently.
    return own != null &&
        own.reset != reset &&
        resets.values.any(
          (other) => other.reset == reset && other.observations >= 3,
        );
  }

  bool _sessionMatchesAccount(String sessionKey, String? account) {
    final binding = _database.select(
      'SELECT account_key FROM claude_session_accounts WHERE session_key = ?',
      [sessionKey],
    );
    if (binding.isNotEmpty) return binding.single['account_key'] == account;

    final history = _database.select(
      '''
      SELECT DISTINCT account_key
      FROM quota_snapshots
      WHERE provider = 'claude' AND session_key = ?
      LIMIT 2
      ''',
      [sessionKey],
    );
    if (history.length > 1) return false;
    final initial = history.isEmpty ? account : history.single['account_key'];
    _database.execute(
      'INSERT INTO claude_session_accounts (session_key, account_key) VALUES (?, ?)',
      [sessionKey, initial],
    );
    return initial == account;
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
