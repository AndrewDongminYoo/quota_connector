import 'dart:io';

import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:quota_connector/src/provider_status_transition.dart';
import 'package:quota_connector/src/sqlite_provider_status_store.dart';
import 'package:quota_connector/src/sqlite_provider_status_transition_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temporaryDirectory;
  late String databasePath;
  late SqliteProviderStatusStore pollStore;
  late SqliteProviderStatusTransitionStore transitionStore;
  final now = DateTime.parse('2026-09-04T01:00:00Z');

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'provider-status-transition-store-test-',
    );
    databasePath = '${temporaryDirectory.path}/quota.sqlite';
    pollStore = SqliteProviderStatusStore.open(databasePath);
    transitionStore = SqliteProviderStatusTransitionStore.open(databasePath);
  });

  tearDown(() async {
    transitionStore.close();
    pollStore.close();
    await temporaryDirectory.delete(recursive: true);
  });

  test('a fresh complete normal poll creates a silent baseline', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 9, seconds: 59)),
      statuses: const ['operational', 'operational'],
    );

    final result = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(result.claim, isNull);
    expect(result.pendingTransitionCount, 0);
    expect(_states(databasePath), [
      {
        'provider': 'codex',
        'state': 'operational',
        'observed_at_ms': now
            .subtract(const Duration(minutes: 9, seconds: 59))
            .millisecondsSinceEpoch,
        'transitioned_at_ms': now.millisecondsSinceEpoch,
      },
    ]);
  });

  test('a first fresh actual incident is claimed only once', () {
    final observedAt = now.subtract(const Duration(minutes: 1));
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: observedAt,
      statuses: const ['major_outage', 'operational'],
    );

    final first = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );
    final second = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(first.pendingTransitionCount, 1);
    expect(first.claim, isNotNull);
    expect(first.claim!.transitions, hasLength(1));
    expect(first.claim!.transitions.single.provider, 'codex');
    expect(
      first.claim!.transitions.single.kind,
      ProviderStatusTransitionKind.incident,
    );
    expect(first.claim!.transitions.single.observedAt, observedAt);
    expect(first.claim!.transitions.single.components, const [
      (name: 'Codex API', status: 'major_outage'),
      (name: 'CLI', status: 'operational'),
    ]);
    expect(second.claim, isNull);
    expect(second.pendingTransitionCount, 0);
    expect(_attempts(databasePath), [
      {
        'id': first.claim!.attemptId,
        'attempted_at_ms': now.millisecondsSinceEpoch,
        'transition_count': 1,
        'delivered': 0,
        'error_category': null,
      },
    ]);
  });

  test('an operational provider transitions to incident', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 2)),
      statuses: const ['operational', 'operational'],
    );
    transitionStore.applyLatest(
      now: now.subtract(const Duration(minutes: 1)),
      allowNotificationClaims: true,
    );
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now,
      statuses: const ['degraded_performance', 'operational'],
    );

    final result = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(
      result.claim!.transitions.single.kind,
      ProviderStatusTransitionKind.incident,
    );
    expect(_states(databasePath).single['state'], 'incident');
  });

  test('a repeated or changed incident creates no new claim', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 3)),
      statuses: const ['minor_outage', 'operational'],
    );
    final initial = transitionStore.applyLatest(
      now: now.subtract(const Duration(minutes: 2)),
      allowNotificationClaims: true,
    );
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 1)),
      statuses: const ['major_outage', 'partial_outage'],
    );

    final changed = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(changed.claim, isNull);
    expect(changed.pendingTransitionCount, 0);
    expect(_attempts(databasePath), hasLength(1));
    expect(_attempts(databasePath).single['id'], initial.claim!.attemptId);
  });

  test('an identical incident at a later observation creates no claim', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 3)),
      statuses: const ['minor_outage', 'operational'],
    );
    final initial = transitionStore.applyLatest(
      now: now.subtract(const Duration(minutes: 2)),
      allowNotificationClaims: true,
    );
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 1)),
      statuses: const ['minor_outage', 'operational'],
    );

    final repeated = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(repeated.claim, isNull);
    expect(repeated.pendingTransitionCount, 0);
    expect(_states(databasePath).single['state'], 'incident');
    expect(_attempts(databasePath), hasLength(1));
    expect(_attempts(databasePath).single['id'], initial.claim!.attemptId);
  });

  test('an incident recovers only from a fresh complete full normal poll', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 2)),
      statuses: const ['major_outage', 'operational'],
    );
    transitionStore.applyLatest(
      now: now.subtract(const Duration(minutes: 1)),
      allowNotificationClaims: true,
    );
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now,
      statuses: const ['operational', 'operational'],
    );

    final result = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(
      result.claim!.transitions.single.kind,
      ProviderStatusTransitionKind.recovered,
    );
    expect(_states(databasePath).single['state'], 'operational');
  });

  test('failed, degraded-normal, and missing-only polls preserve incident', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 4)),
      statuses: const ['major_outage', 'operational'],
    );
    transitionStore.applyLatest(
      now: now.subtract(const Duration(minutes: 3)),
      allowNotificationClaims: true,
    );

    pollStore.saveFailure(
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 2)),
      errorCategory: 'status_feed_unreachable',
    );
    expect(
      transitionStore
          .applyLatest(now: now, allowNotificationClaims: true)
          .claim,
      isNull,
    );

    _saveDegraded(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 1)),
      components: const [(name: 'Codex API', status: 'operational')],
    );
    expect(
      transitionStore
          .applyLatest(now: now, allowNotificationClaims: true)
          .claim,
      isNull,
    );

    _saveDegraded(
      pollStore,
      provider: 'codex',
      observedAt: now,
      components: const [],
    );
    final missingOnly = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(missingOnly.claim, isNull);
    expect(_states(databasePath).single['state'], 'incident');
    expect(_attempts(databasePath), hasLength(1));
  });

  test('a degraded poll with incident evidence opens an incident', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 2)),
      statuses: const ['operational', 'operational'],
    );
    transitionStore.applyLatest(
      now: now.subtract(const Duration(minutes: 1)),
      allowNotificationClaims: true,
    );
    _saveDegraded(
      pollStore,
      provider: 'codex',
      observedAt: now,
      components: const [(name: 'Codex API', status: 'degraded_performance')],
    );

    final result = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(
      result.claim!.transitions.single.kind,
      ProviderStatusTransitionKind.incident,
    );
  });

  test('a poll exactly ten minutes old is stale', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now.subtract(const Duration(minutes: 10)),
      statuses: const ['operational', 'operational'],
    );

    final result = transitionStore.applyLatest(
      now: now.toLocal(),
      allowNotificationClaims: true,
    );

    expect(result.claim, isNull);
    expect(result.pendingTransitionCount, 0);
    expect(_states(databasePath), isEmpty);
  });

  test(
    'future polls create no baseline, transition, pending work, or attempt',
    () {
      _saveComplete(
        pollStore,
        provider: 'claude',
        observedAt: now.subtract(const Duration(minutes: 2)),
        statuses: const ['operational', 'operational'],
      );
      transitionStore.applyLatest(
        now: now.subtract(const Duration(minutes: 1)),
        allowNotificationClaims: true,
      );
      _saveComplete(
        pollStore,
        provider: 'codex',
        observedAt: now.subtract(const Duration(minutes: 2)),
        statuses: const ['operational', 'operational'],
      );
      _saveComplete(
        pollStore,
        provider: 'codex',
        observedAt: now.add(const Duration(seconds: 1)),
        statuses: const ['operational', 'operational'],
      );
      _saveComplete(
        pollStore,
        provider: 'claude',
        observedAt: now.add(const Duration(seconds: 1)),
        statuses: const ['major_outage', 'operational'],
      );

      final result = transitionStore.applyLatest(
        now: now,
        allowNotificationClaims: true,
      );

      expect(result.claim, isNull);
      expect(result.pendingTransitionCount, 0);
      expect(_states(databasePath), [
        {
          'provider': 'claude',
          'state': 'operational',
          'observed_at_ms': now
              .subtract(const Duration(minutes: 2))
              .millisecondsSinceEpoch,
          'transitioned_at_ms': now
              .subtract(const Duration(minutes: 1))
              .millisecondsSinceEpoch,
        },
      ]);
      expect(_attempts(databasePath), isEmpty);
    },
  );

  test('two provider transitions share one attempt', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now,
      statuses: const ['major_outage', 'operational'],
    );
    _saveComplete(
      pollStore,
      provider: 'claude',
      observedAt: now,
      statuses: const ['operational', 'partial_outage'],
    );

    final result = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );

    expect(result.claim!.transitions, hasLength(2));
    expect(result.claim!.transitions.map((transition) => transition.provider), [
      'claude',
      'codex',
    ]);
    expect(_attempts(databasePath), hasLength(1));
    expect(_attempts(databasePath).single['transition_count'], 2);
    expect(_attempts(databasePath).single['delivered'], 0);
  });

  test(
    'disabled claims apply baselines and leave alerting changes pending',
    () {
      _saveComplete(
        pollStore,
        provider: 'codex',
        observedAt: now,
        statuses: const ['operational', 'operational'],
      );
      _saveComplete(
        pollStore,
        provider: 'claude',
        observedAt: now,
        statuses: const ['major_outage', 'operational'],
      );

      final blocked = transitionStore.applyLatest(
        now: now,
        allowNotificationClaims: false,
      );

      expect(blocked.claim, isNull);
      expect(blocked.pendingTransitionCount, 1);
      expect(_states(databasePath), [
        {
          'provider': 'codex',
          'state': 'operational',
          'observed_at_ms': now.millisecondsSinceEpoch,
          'transitioned_at_ms': now.millisecondsSinceEpoch,
        },
      ]);
      expect(_attempts(databasePath), isEmpty);

      final allowed = transitionStore.applyLatest(
        now: now,
        allowNotificationClaims: true,
      );
      expect(allowed.claim!.transitions.single.provider, 'claude');
    },
  );

  test('delivery results update known attempts and reject unknown ids', () {
    _saveComplete(
      pollStore,
      provider: 'codex',
      observedAt: now,
      statuses: const ['major_outage', 'operational'],
    );
    final claim = transitionStore
        .applyLatest(now: now, allowNotificationClaims: true)
        .claim!;

    transitionStore.markFailed(claim.attemptId, 'apns_connection_error');
    expect(_attempts(databasePath).single['delivered'], 0);
    expect(
      _attempts(databasePath).single['error_category'],
      'apns_connection_error',
    );

    final retry = transitionStore.applyLatest(
      now: now,
      allowNotificationClaims: true,
    );
    expect(retry.claim, isNull);

    transitionStore.markDelivered(claim.attemptId);
    expect(_attempts(databasePath).single['delivered'], 1);
    expect(_attempts(databasePath).single['error_category'], isNull);
    expect(() => transitionStore.markDelivered(999), throwsStateError);
    expect(
      () => transitionStore.markFailed(999, 'apns_http_error'),
      throwsStateError,
    );
    expect(
      () => transitionStore.markFailed(claim.attemptId, 'raw APNs body'),
      throwsArgumentError,
    );
  });

  test('the transition schema has only the approved columns', () {
    final database = sqlite3.open(databasePath);
    addTearDown(database.close);

    expect(
      database
          .select('PRAGMA table_info(provider_status_notification_states)')
          .map((row) => row['name']),
      ['provider', 'state', 'observed_at_ms', 'transitioned_at_ms'],
    );
    expect(
      database
          .select('PRAGMA table_info(provider_status_push_attempts)')
          .map((row) => row['name']),
      [
        'id',
        'attempted_at_ms',
        'transition_count',
        'delivered',
        'error_category',
      ],
    );
  });

  test('the SQLite store satisfies the transition store interface', () {
    final ProviderStatusTransitionStore store = transitionStore;

    expect(store, same(transitionStore));
  });
}

void _saveComplete(
  SqliteProviderStatusStore store, {
  required String provider,
  required DateTime observedAt,
  required List<String> statuses,
}) {
  final names = provider == 'codex'
      ? const ['Codex API', 'CLI']
      : const ['Claude Code', 'Claude API (api.anthropic.com)'];
  store.savePoll(
    ProviderStatusPoll(
      provider: provider,
      observedAt: observedAt,
      status: ProviderStatusPollStatus.complete,
      errorCategory: null,
      components: [
        for (var index = 0; index < names.length; index++)
          (name: names[index], status: statuses[index]),
      ],
    ),
  );
}

void _saveDegraded(
  SqliteProviderStatusStore store, {
  required String provider,
  required DateTime observedAt,
  required List<ProviderStatusComponent> components,
}) {
  store.savePoll(
    ProviderStatusPoll(
      provider: provider,
      observedAt: observedAt,
      status: ProviderStatusPollStatus.degraded,
      errorCategory: 'watched_component_missing',
      components: components,
    ),
  );
}

List<Map<String, Object?>> _states(String databasePath) {
  final database = sqlite3.open(databasePath);
  try {
    return database
        .select('''
          SELECT provider, state, observed_at_ms, transitioned_at_ms
          FROM provider_status_notification_states
          ORDER BY provider
        ''')
        .map((row) => Map<String, Object?>.from(row))
        .toList();
  } finally {
    database.close();
  }
}

List<Map<String, Object?>> _attempts(String databasePath) {
  final database = sqlite3.open(databasePath);
  try {
    return database
        .select('''
          SELECT id, attempted_at_ms, transition_count, delivered,
                 error_category
          FROM provider_status_push_attempts
          ORDER BY id
        ''')
        .map((row) => Map<String, Object?>.from(row))
        .toList();
  } finally {
    database.close();
  }
}
