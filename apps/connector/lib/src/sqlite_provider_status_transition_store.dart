import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'provider_status_feed_client.dart';
import 'provider_status_transition.dart';
import 'sqlite_table_support.dart';

final class SqliteProviderStatusTransitionStore
    implements ProviderStatusTransitionStore {
  SqliteProviderStatusTransitionStore._(this._database);

  static const _freshnessWindow = Duration(minutes: 10);
  static const _safeFailureCategories = {
    'apns_unregistered',
    'apns_rejected',
    'apns_http_error',
    'apns_connection_error',
    'apns_protocol_error',
  };

  final Database _database;

  static SqliteProviderStatusTransitionStore open(String databasePath) {
    File(databasePath).parent.createSync(recursive: true);
    final database = sqlite3.open(databasePath);
    database.execute('PRAGMA busy_timeout = 100');
    database.execute('''
      CREATE TABLE IF NOT EXISTS provider_status_notification_states (
        provider TEXT PRIMARY KEY,
        state TEXT NOT NULL CHECK (state IN ('operational', 'incident')),
        observed_at_ms INTEGER NOT NULL,
        transitioned_at_ms INTEGER NOT NULL
      )
    ''');
    database.execute('''
      CREATE TABLE IF NOT EXISTS provider_status_push_attempts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        attempted_at_ms INTEGER NOT NULL,
        transition_count INTEGER NOT NULL CHECK (transition_count > 0),
        delivered INTEGER NOT NULL CHECK (delivered IN (0, 1)),
        error_category TEXT
      )
    ''');
    return SqliteProviderStatusTransitionStore._(database);
  }

  @override
  ProviderStatusApplicationResult applyLatest({
    required DateTime now,
    required bool allowNotificationClaims,
  }) => _applyLatest(
    now: now,
    allowNotificationClaims: allowNotificationClaims,
    preview: false,
  ).result;

  /// Counts pending alerts and silent baselines without creating any tables
  /// or writing either notification state or delivery history.
  static ({int pending, int suppressed}) previewLatest(
    String databasePath, {
    required DateTime now,
  }) {
    final database = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    final store = SqliteProviderStatusTransitionStore._(database);
    try {
      database.execute('PRAGMA busy_timeout = 100');
      if (!tableExists(database, 'provider_status_poll_attempts')) {
        return (pending: 0, suppressed: 0);
      }
      final application = store._applyLatest(
        now: now,
        allowNotificationClaims: false,
        preview: true,
      );
      return (
        pending: application.result.pendingTransitionCount,
        suppressed: application.suppressed,
      );
    } finally {
      store.close();
    }
  }

  ({ProviderStatusApplicationResult result, int suppressed}) _applyLatest({
    required DateTime now,
    required bool allowNotificationClaims,
    required bool preview,
  }) {
    final nowMs = now.toUtc().millisecondsSinceEpoch;
    final transitions = <ProviderStatusTransition>[];
    var pendingTransitionCount = 0;
    var suppressed = 0;

    _database.execute(preview ? 'BEGIN' : 'BEGIN IMMEDIATE');
    try {
      final hasNotificationStates =
          !preview ||
          tableExists(_database, 'provider_status_notification_states');
      final latestPolls = _database.select('''
        SELECT attempts.provider,
               attempts.observed_at_ms,
               attempts.status
        FROM provider_status_poll_attempts AS attempts
        INNER JOIN (
          SELECT provider, MAX(observed_at_ms) AS observed_at_ms
          FROM provider_status_poll_attempts
          GROUP BY provider
        ) AS latest
          ON latest.provider = attempts.provider
         AND latest.observed_at_ms = attempts.observed_at_ms
        ORDER BY attempts.provider
      ''');

      for (final poll in latestPolls) {
        final provider = poll['provider'] as String;
        final observedAtMs = poll['observed_at_ms'] as int;
        final pollStatus = poll['status'] as String;
        final ageMs = nowMs - observedAtMs;
        if (ageMs < 0 ||
            ageMs >= _freshnessWindow.inMilliseconds ||
            pollStatus == ProviderStatusPollStatus.failed.name) {
          continue;
        }

        final watchedNames = watchedProviderComponents[provider];
        if (watchedNames == null) {
          continue;
        }
        final components = _readComponents(provider, observedAtMs);
        final watchedComponents = [
          for (final name in watchedNames)
            for (final component in components)
              if (component.name == name) component,
        ];
        final hasIncidentEvidence = watchedComponents.any(
          (component) => component.status != 'operational',
        );
        final completeAndOperational =
            pollStatus == ProviderStatusPollStatus.complete.name &&
            watchedComponents.length == watchedNames.length &&
            watchedNames.every(
              (name) => watchedComponents.any(
                (component) =>
                    component.name == name && component.status == 'operational',
              ),
            );
        final stateRow = hasNotificationStates
            ? _database.select(
                '''
            SELECT state
            FROM provider_status_notification_states
            WHERE provider = ?
                ''',
                [provider],
              )
            : null;
        final currentState = stateRow == null || stateRow.isEmpty
            ? null
            : ProviderNotificationState.values.byName(
                stateRow.single['state'] as String,
              );

        if (currentState == null && completeAndOperational) {
          suppressed++;
          if (!preview) {
            _writeState(
              provider: provider,
              state: ProviderNotificationState.operational,
              observedAtMs: observedAtMs,
              transitionedAtMs: nowMs,
            );
          }
          continue;
        }

        final transitionKind = switch (currentState) {
          null when hasIncidentEvidence =>
            ProviderStatusTransitionKind.incident,
          ProviderNotificationState.operational when hasIncidentEvidence =>
            ProviderStatusTransitionKind.incident,
          ProviderNotificationState.incident when completeAndOperational =>
            ProviderStatusTransitionKind.recovered,
          _ => null,
        };
        if (transitionKind == null) {
          continue;
        }

        pendingTransitionCount++;
        if (!allowNotificationClaims) {
          continue;
        }
        final nextState =
            transitionKind == ProviderStatusTransitionKind.incident
            ? ProviderNotificationState.incident
            : ProviderNotificationState.operational;
        _writeState(
          provider: provider,
          state: nextState,
          observedAtMs: observedAtMs,
          transitionedAtMs: nowMs,
        );
        transitions.add(
          ProviderStatusTransition(
            provider: provider,
            kind: transitionKind,
            observedAt: DateTime.fromMillisecondsSinceEpoch(
              observedAtMs,
              isUtc: true,
            ),
            components: watchedComponents,
          ),
        );
      }

      ProviderStatusClaim? claim;
      if (transitions.isNotEmpty) {
        _database.execute(
          '''
            INSERT INTO provider_status_push_attempts (
              attempted_at_ms, transition_count, delivered, error_category
            ) VALUES (?, ?, 0, NULL)
          ''',
          [nowMs, transitions.length],
        );
        final attemptId =
            _database.select('SELECT last_insert_rowid() AS id').single['id']
                as int;
        claim = ProviderStatusClaim(
          attemptId: attemptId,
          transitions: transitions,
        );
      }
      _database.execute('COMMIT');
      return (
        result: ProviderStatusApplicationResult(
          claim: claim,
          pendingTransitionCount: pendingTransitionCount,
        ),
        suppressed: suppressed,
      );
    } catch (_) {
      _database.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  void markDelivered(int attemptId) {
    _database.execute(
      '''
        UPDATE provider_status_push_attempts
        SET delivered = 1, error_category = NULL
        WHERE id = ?
      ''',
      [attemptId],
    );
    _requireKnownAttempt(attemptId);
  }

  @override
  void markFailed(int attemptId, String category) {
    if (!_safeFailureCategories.contains(category)) {
      throw ArgumentError.value(category, 'category', 'is not a safe category');
    }
    _database.execute(
      '''
        UPDATE provider_status_push_attempts
        SET delivered = 0, error_category = ?
        WHERE id = ?
      ''',
      [category, attemptId],
    );
    _requireKnownAttempt(attemptId);
  }

  List<ProviderStatusComponent> _readComponents(
    String provider,
    int observedAtMs,
  ) {
    return _database
        .select(
          '''
            SELECT component_name, component_status
            FROM provider_status_component_snapshots
            WHERE provider = ? AND observed_at_ms = ?
            ORDER BY component_name
          ''',
          [provider, observedAtMs],
        )
        .map(
          (row) => (
            name: row['component_name'] as String,
            status: row['component_status'] as String,
          ),
        )
        .toList();
  }

  void _writeState({
    required String provider,
    required ProviderNotificationState state,
    required int observedAtMs,
    required int transitionedAtMs,
  }) {
    _database.execute(
      '''
        INSERT INTO provider_status_notification_states (
          provider, state, observed_at_ms, transitioned_at_ms
        ) VALUES (?, ?, ?, ?)
        ON CONFLICT(provider) DO UPDATE SET
          state = excluded.state,
          observed_at_ms = excluded.observed_at_ms,
          transitioned_at_ms = excluded.transitioned_at_ms
      ''',
      [provider, state.name, observedAtMs, transitionedAtMs],
    );
  }

  void _requireKnownAttempt(int attemptId) {
    final changed = _database.select('SELECT changes() AS count').single;
    if (changed['count'] == 0) {
      throw StateError('Unknown provider status attempt: $attemptId');
    }
  }

  void close() => _database.close();
}
