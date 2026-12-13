import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/apns_credentials.dart';
import 'package:quota_connector/src/apns_delivery.dart';
import 'package:quota_connector/src/monitor_provider_status_command.dart';
import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:quota_connector/src/provider_status_transition.dart';
import 'package:quota_connector/src/push_registration.dart';
import 'package:quota_connector/src/push_registration_source.dart';
import 'package:quota_connector/src/sqlite_provider_status_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.parse('2026-09-04T01:02:03Z');
  const databasePath = '/tmp/provider-status.sqlite';
  const registrationPath = '/tmp/push-registration.json';

  test('the help example previews a quota-only database without initializing alerts', () async {
    final directory = Directory.systemTemp.createTempSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/quota.sqlite3');
    final db = sqlite3.open(file.path);
    db.execute('CREATE TABLE quota_snapshots (id INTEGER PRIMARY KEY)');
    db.close();
    final before = file.readAsBytesSync();
    final result = await MonitorProviderStatusCommand().run([
      '--json',
      '--dry-run',
      '--database',
      file.path,
    ]);
    expect(result.exitCode, 0);
    expect(result.payload['pendingTransitions'], 0);
    expect(result.payload['suppressedTransitions'], 0);
    expect(file.readAsBytesSync(), before);
  });

  group('renderProviderStatusAlert', () {
    test('renders one Claude incident component with the approved text', () {
      final body = renderProviderStatusAlert([
        _transition(
          provider: 'claude',
          kind: ProviderStatusTransitionKind.incident,
          components: const [
            (name: 'Claude Code', status: 'degraded_performance'),
            (name: 'Claude API (api.anthropic.com)', status: 'operational'),
          ],
        ),
      ]);

      expect(
        body,
        'Claude reports a service issue: '
        'Claude Code (degraded performance).',
      );
    });

    test('renders one recovery with the approved text', () {
      final body = renderProviderStatusAlert([
        _transition(
          provider: 'claude',
          kind: ProviderStatusTransitionKind.recovered,
        ),
      ]);

      expect(body, 'Claude recovered.');
    });

    test('orders providers and incident components deterministically', () {
      final body = renderProviderStatusAlert([
        _transition(
          provider: 'claude',
          kind: ProviderStatusTransitionKind.recovered,
        ),
        _transition(
          provider: 'codex',
          kind: ProviderStatusTransitionKind.incident,
          components: const [
            (name: 'CLI', status: 'partial_outage'),
            (name: 'Codex API', status: 'major_outage'),
            (name: 'Unwatched', status: 'major_outage'),
          ],
        ),
      ]);

      expect(
        body,
        'Codex reports a service issue: Codex API (major outage), '
        'CLI (partial outage).\nClaude recovered.',
      );
    });

    test('replaces unsafe statuses and keeps the APNs payload bounded', () {
      final unsafeStatuses = [
        '\u0000codex_api_${'x' * 5000}\n',
        '\u0000cli_${'y' * 5000}\n',
        '\u0000claude_code_${'z' * 5000}\n',
        '\u0000claude_api_${'w' * 5000}\n',
      ];

      final body = renderProviderStatusAlert([
        _transition(
          provider: 'claude',
          kind: ProviderStatusTransitionKind.incident,
          components: [
            (name: 'Claude Code', status: unsafeStatuses[2]),
            (name: 'Claude API (api.anthropic.com)', status: unsafeStatuses[3]),
          ],
        ),
        _transition(
          provider: 'codex',
          kind: ProviderStatusTransitionKind.incident,
          components: [
            (name: 'CLI', status: unsafeStatuses[1]),
            (name: 'Codex API', status: unsafeStatuses[0]),
          ],
        ),
      ]);

      expect(
        body,
        'Codex reports a service issue: Codex API (issue), CLI (issue).\n'
        'Claude reports a service issue: Claude Code (issue), '
        'Claude API (api.anthropic.com) (issue).',
      );
      for (final unsafeStatus in unsafeStatuses) {
        expect(body, isNot(contains(unsafeStatus)));
      }
      final payload = jsonEncode({
        'aps': {
          'alert': {'body': body},
        },
      });
      expect(utf8.encode(payload), hasLength(lessThan(4096)));
    });
  });

  group('MonitorProviderStatusCommand arguments', () {
    for (final testCase in <({String name, List<String> arguments})>[
      (
        name: 'missing JSON flag',
        arguments: const ['--database', databasePath],
      ),
      (
        name: 'duplicate JSON flag',
        arguments: const ['--json', '--json', '--database', databasePath],
      ),
      (
        name: 'duplicate dry-run flag',
        arguments: const [
          '--json',
          '--database',
          databasePath,
          '--dry-run',
          '--dry-run',
        ],
      ),
      (name: 'missing database', arguments: const ['--json']),
      (
        name: 'missing database value',
        arguments: const ['--json', '--database'],
      ),
      (
        name: 'duplicate database',
        arguments: const [
          '--json',
          '--database',
          databasePath,
          '--database',
          databasePath,
        ],
      ),
      (
        name: 'relative database',
        arguments: const ['--json', '--database', 'provider-status.sqlite'],
      ),
      (
        name: 'missing registration value',
        arguments: const [
          '--json',
          '--database',
          databasePath,
          '--registration-file',
        ],
      ),
      (
        name: 'duplicate registration file',
        arguments: const [
          '--json',
          '--database',
          databasePath,
          '--registration-file',
          registrationPath,
          '--registration-file',
          registrationPath,
        ],
      ),
      (
        name: 'relative registration file',
        arguments: const [
          '--json',
          '--database',
          databasePath,
          '--registration-file',
          'push-registration.json',
        ],
      ),
      (
        name: 'unknown argument',
        arguments: const ['--json', '--database', databasePath, '--verbose'],
      ),
    ]) {
      test('rejects ${testCase.name} before opening the store', () async {
        var storeOpened = false;
        final harness = _Harness(
          now: now,
          transitionResults: const [],
          onOpenStore: () => storeOpened = true,
        );

        final result = await harness.command.run(testCase.arguments);

        expect(result.exitCode, 64);
        expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
        expect(storeOpened, isFalse);
      });
    }
  });

  test(
    'previews silent baselines and pending incidents without writing',
    () async {
      final directory = Directory.systemTemp.createTempSync('monitor-preview-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final dbPath = '${directory.path}/quota.sqlite';
      final pollStore = SqliteProviderStatusStore.open(dbPath);
      addTearDown(pollStore.close);
      void savePoll(String provider, List<ProviderStatusComponent> components) {
        pollStore.savePoll(
          ProviderStatusPoll(
            provider: provider,
            observedAt: now,
            status: ProviderStatusPollStatus.complete,
            errorCategory: null,
            components: components,
          ),
        );
      }

      savePoll('claude', const [
        (name: 'Claude Code', status: 'operational'),
        (name: 'Claude API (api.anthropic.com)', status: 'operational'),
      ]);
      savePoll('codex', const [
        (name: 'Codex API', status: 'major_outage'),
        (name: 'CLI', status: 'operational'),
      ]);

      final registration = _FakeRegistrationSource(
        PushRegistrationAvailable(
          PushRegistration(
            deviceToken: 'device-token-fixture',
            environment: ApnsEnvironment.development,
            registeredAt: now,
          ),
        ),
      );
      final credentials = _FakeCredentialSource(
        ApnsAuthorizationAvailable(
          ApnsAuthorizationToken(value: 'authorization-fixture', issuedAt: now),
        ),
      );
      final delivery = _FakeDelivery(const ApnsDeliverySucceeded());
      final command = MonitorProviderStatusCommand(
        registrationSource: registration,
        credentialSource: credentials,
        delivery: delivery,
        clock: () => now,
      );
      final args = ['--json', '--database', dbPath];
      final before = File(dbPath).readAsBytesSync();
      for (var attempt = 0; attempt < 2; attempt++) {
        final preview = await command.run([...args, '--dry-run']);
        expect(preview.exitCode, 0);
        expect(preview.payload, {
          'accepted': true,
          'dryRun': true,
          'pendingTransitions': 1,
          'suppressedTransitions': 1,
        });
      }
      expect(File(dbPath).readAsBytesSync(), before);
      expect(registration.loadCount, 0);
      expect(credentials.loadCount, 0);
      expect(delivery.calls, isEmpty);

      final live = await command.run(args);
      expect(live.exitCode, 0);
      expect(live.payload['deliveredTransitions'], 1);
      expect(delivery.calls, hasLength(1));
      final beforeRepeat = File(dbPath).readAsBytesSync();
      final claimed = await command.run([...args, '--dry-run']);
      expect(claimed.exitCode, 0);
      expect(claimed.payload['pendingTransitions'], 0);
      expect(claimed.payload['suppressedTransitions'], 0);
      expect(File(dbPath).readAsBytesSync(), beforeRepeat);
      final repeat = await command.run(args);
      expect(repeat.payload['deliveredTransitions'], 0);
      expect(registration.loadCount, 1);
      expect(credentials.loadCount, 1);
      expect(delivery.calls, hasLength(1));
    },
  );

  test('applies silent baselines and skips all notification inputs', () async {
    final harness = _Harness(
      now: now,
      transitionResults: const [
        ProviderStatusApplicationResult(claim: null, pendingTransitionCount: 0),
      ],
    );

    final result = await harness.command.run(const [
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'pendingTransitions': 0,
      'claimedTransitions': 0,
      'deliveredTransitions': 0,
    });
    expect(harness.store.allowNotificationClaims, [false]);
    expect(harness.registrationSource.loadCount, 0);
    expect(harness.credentialSource.loadCount, 0);
    expect(harness.delivery.calls, isEmpty);
    expect(harness.store.closed, isTrue);
  });

  test(
    'missing registration returns its safe category without claiming',
    () async {
      final harness = _Harness(
        now: now,
        transitionResults: const [
          ProviderStatusApplicationResult(
            claim: null,
            pendingTransitionCount: 1,
          ),
        ],
        registrationResult: const PushRegistrationUnavailable(
          'registration_missing',
        ),
      );

      final result = await harness.command.run(const [
        '--json',
        '--database',
        databasePath,
        '--registration-file',
        registrationPath,
      ]);

      expect(result.exitCode, 1);
      expect(result.payload, {
        'accepted': false,
        'pendingTransitions': 1,
        'claimedTransitions': 0,
        'deliveredTransitions': 0,
        'error': 'registration_missing',
      });
      expect(harness.registrationSource.overridePaths, [registrationPath]);
      expect(harness.credentialSource.loadCount, 0);
      expect(harness.store.allowNotificationClaims, [false]);
      expect(harness.delivery.calls, isEmpty);
    },
  );

  test(
    'missing credentials returns its safe category without claiming',
    () async {
      final harness = _Harness(
        now: now,
        transitionResults: const [
          ProviderStatusApplicationResult(
            claim: null,
            pendingTransitionCount: 2,
          ),
        ],
        credentialResult: const ApnsAuthorizationUnavailable(
          'credential_unavailable',
        ),
      );

      final result = await harness.command.run(const [
        '--json',
        '--database',
        databasePath,
      ]);

      expect(result.exitCode, 1);
      expect(result.payload, {
        'accepted': false,
        'pendingTransitions': 2,
        'claimedTransitions': 0,
        'deliveredTransitions': 0,
        'error': 'credential_unavailable',
      });
      expect(harness.registrationSource.loadCount, 1);
      expect(harness.credentialSource.loadedAt, [now]);
      expect(harness.store.allowNotificationClaims, [false]);
      expect(harness.delivery.calls, isEmpty);
    },
  );

  test('a vanished transition after readiness sends nothing', () async {
    final harness = _Harness(
      now: now,
      transitionResults: const [
        ProviderStatusApplicationResult(claim: null, pendingTransitionCount: 1),
        ProviderStatusApplicationResult(claim: null, pendingTransitionCount: 0),
      ],
    );

    final result = await harness.command.run(const [
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'pendingTransitions': 0,
      'claimedTransitions': 0,
      'deliveredTransitions': 0,
    });
    expect(harness.store.allowNotificationClaims, [false, true]);
    expect(harness.delivery.calls, isEmpty);
  });

  test('one grouped delivery marks the claim delivered', () async {
    final claim = ProviderStatusClaim(
      attemptId: 41,
      transitions: [
        _transition(
          provider: 'claude',
          kind: ProviderStatusTransitionKind.recovered,
        ),
        _transition(
          provider: 'codex',
          kind: ProviderStatusTransitionKind.incident,
          components: const [
            (name: 'Codex API', status: 'degraded_performance'),
            (name: 'CLI', status: 'operational'),
          ],
        ),
      ],
    );
    final harness = _Harness(
      now: now,
      transitionResults: [
        const ProviderStatusApplicationResult(
          claim: null,
          pendingTransitionCount: 2,
        ),
        ProviderStatusApplicationResult(
          claim: claim,
          pendingTransitionCount: 2,
        ),
      ],
    );

    final result = await harness.command.run(const [
      '--json',
      '--database',
      databasePath,
    ]);

    expect(result.exitCode, 0);
    expect(result.payload, {
      'accepted': true,
      'pendingTransitions': 2,
      'claimedTransitions': 2,
      'deliveredTransitions': 2,
    });
    expect(harness.delivery.calls, hasLength(1));
    final call = harness.delivery.calls.single;
    expect(call.registration, same(harness.registration));
    expect(call.authorizationToken, same(harness.authorizationToken));
    expect(call.attemptedAt, now);
    expect(
      call.body,
      'Codex reports a service issue: '
      'Codex API (degraded performance).\nClaude recovered.',
    );
    expect(harness.store.deliveredAttemptIds, [41]);
    expect(harness.store.failedAttempts, isEmpty);
  });

  test(
    'delivery failure records only its safe category and is not retried',
    () async {
      final claim = ProviderStatusClaim(
        attemptId: 42,
        transitions: [
          _transition(
            provider: 'claude',
            kind: ProviderStatusTransitionKind.incident,
            components: const [(name: 'Claude Code', status: 'major_outage')],
          ),
        ],
      );
      final harness = _Harness(
        now: now,
        transitionResults: [
          const ProviderStatusApplicationResult(
            claim: null,
            pendingTransitionCount: 1,
          ),
          ProviderStatusApplicationResult(
            claim: claim,
            pendingTransitionCount: 1,
          ),
        ],
        deliveryResult: const ApnsDeliveryFailed(
          ApnsDeliveryFailure.unregistered,
        ),
      );

      final result = await harness.command.run(const [
        '--json',
        '--database',
        databasePath,
      ]);

      expect(result.exitCode, 1);
      expect(result.payload, {
        'accepted': false,
        'pendingTransitions': 1,
        'claimedTransitions': 1,
        'deliveredTransitions': 0,
        'error': 'apns_unregistered',
      });
      expect(harness.delivery.calls, hasLength(1));
      expect(harness.store.deliveredAttemptIds, isEmpty);
      expect(harness.store.failedAttempts, [
        (attemptId: 42, category: 'apns_unregistered'),
      ]);
      expect(result.payload.toString(), isNot(contains('major outage')));
      expect(result.payload.toString(), isNot(contains('device-token-secret')));
      expect(
        result.payload.toString(),
        isNot(contains('authorization-secret')),
      );
    },
  );

  test(
    'an unexpected delivery exception records a safe protocol failure',
    () async {
      final claim = ProviderStatusClaim(
        attemptId: 43,
        transitions: [
          _transition(
            provider: 'claude',
            kind: ProviderStatusTransitionKind.incident,
            components: const [(name: 'Claude Code', status: 'major_outage')],
          ),
        ],
      );
      final harness = _Harness(
        now: now,
        transitionResults: [
          const ProviderStatusApplicationResult(
            claim: null,
            pendingTransitionCount: 1,
          ),
          ProviderStatusApplicationResult(
            claim: claim,
            pendingTransitionCount: 1,
          ),
        ],
        deliveryException: const _DeliveryMarkerException(
          'delivery-marker-secret',
        ),
      );

      final result = await harness.command.run(const [
        '--json',
        '--database',
        databasePath,
        '--registration-file',
        registrationPath,
      ]);

      expect(result.exitCode, 1);
      expect(result.payload, {
        'accepted': false,
        'pendingTransitions': 1,
        'claimedTransitions': 1,
        'deliveredTransitions': 0,
        'error': 'apns_protocol_error',
      });
      expect(harness.delivery.calls, hasLength(1));
      expect(harness.store.allowNotificationClaims, [false, true]);
      expect(harness.store.deliveredAttemptIds, isEmpty);
      expect(harness.store.failedAttempts, [
        (attemptId: 43, category: 'apns_protocol_error'),
      ]);
      final safeResult = result.payload.toString();
      expect(safeResult, isNot(contains('delivery-marker-secret')));
      expect(safeResult, isNot(contains('major outage')));
      expect(safeResult, isNot(contains('device-token-secret')));
      expect(safeResult, isNot(contains('authorization-secret')));
      expect(safeResult, isNot(contains(databasePath)));
      expect(safeResult, isNot(contains(registrationPath)));
    },
  );
}

ProviderStatusTransition _transition({
  required String provider,
  required ProviderStatusTransitionKind kind,
  List<({String name, String status})> components = const [],
}) {
  return ProviderStatusTransition(
    provider: provider,
    kind: kind,
    observedAt: DateTime.parse('2026-09-04T01:00:00Z'),
    components: components,
  );
}

final class _Harness {
  _Harness({
    required DateTime now,
    required List<ProviderStatusApplicationResult> transitionResults,
    PushRegistrationLoadResult? registrationResult,
    ApnsAuthorizationLoadResult? credentialResult,
    ApnsDeliveryResult deliveryResult = const ApnsDeliverySucceeded(),
    Object? deliveryException,
    void Function()? onOpenStore,
  }) : registration = PushRegistration(
         deviceToken: 'device-token-secret',
         environment: ApnsEnvironment.development,
         registeredAt: now,
       ),
       authorizationToken = ApnsAuthorizationToken(
         value: 'authorization-secret',
         issuedAt: now,
       ),
       store = _FakeTransitionStore(transitionResults),
       delivery = _FakeDelivery(deliveryResult, exception: deliveryException) {
    registrationSource = _FakeRegistrationSource(
      registrationResult ?? PushRegistrationAvailable(registration),
    );
    credentialSource = _FakeCredentialSource(
      credentialResult ?? ApnsAuthorizationAvailable(authorizationToken),
    );
    command = MonitorProviderStatusCommand(
      registrationSource: registrationSource,
      credentialSource: credentialSource,
      transitionStoreFactory: (_) {
        onOpenStore?.call();
        return store;
      },
      delivery: delivery,
      clock: () => now,
    );
  }

  final PushRegistration registration;
  final ApnsAuthorizationToken authorizationToken;
  final _FakeTransitionStore store;
  final _FakeDelivery delivery;
  late final _FakeRegistrationSource registrationSource;
  late final _FakeCredentialSource credentialSource;
  late final MonitorProviderStatusCommand command;
}

final class _FakeRegistrationSource implements PushRegistrationSource {
  _FakeRegistrationSource(this.result);

  final PushRegistrationLoadResult result;
  final List<String?> overridePaths = [];

  int get loadCount => overridePaths.length;

  @override
  PushRegistrationLoadResult load({String? overridePath}) {
    overridePaths.add(overridePath);
    return result;
  }
}

final class _FakeCredentialSource implements ApnsCredentialSource {
  _FakeCredentialSource(this.result);

  final ApnsAuthorizationLoadResult result;
  final List<DateTime> loadedAt = [];

  int get loadCount => loadedAt.length;

  @override
  Future<ApnsAuthorizationLoadResult> load(DateTime now) async {
    loadedAt.add(now);
    return result;
  }
}

final class _FakeTransitionStore implements ProviderStatusTransitionStore {
  _FakeTransitionStore(List<ProviderStatusApplicationResult> results)
    : _results = List.of(results);

  final List<ProviderStatusApplicationResult> _results;
  final List<bool> allowNotificationClaims = [];
  final List<int> deliveredAttemptIds = [];
  final List<({int attemptId, String category})> failedAttempts = [];
  var closed = false;

  @override
  ProviderStatusApplicationResult applyLatest({
    required DateTime now,
    required bool allowNotificationClaims,
  }) {
    this.allowNotificationClaims.add(allowNotificationClaims);
    return _results.removeAt(0);
  }

  @override
  void markDelivered(int attemptId) {
    deliveredAttemptIds.add(attemptId);
  }

  @override
  void markFailed(int attemptId, String category) {
    failedAttempts.add((attemptId: attemptId, category: category));
  }

  void close() {
    closed = true;
  }
}

typedef _DeliveryCall = ({
  PushRegistration registration,
  ApnsAuthorizationToken authorizationToken,
  String body,
  DateTime attemptedAt,
});

final class _FakeDelivery implements ApnsDelivery {
  _FakeDelivery(this.result, {this.exception});

  final ApnsDeliveryResult result;
  final Object? exception;
  final List<_DeliveryCall> calls = [];

  @override
  Future<ApnsDeliveryResult> send({
    required PushRegistration registration,
    required ApnsAuthorizationToken authorizationToken,
    required String body,
    required DateTime attemptedAt,
  }) async {
    calls.add((
      registration: registration,
      authorizationToken: authorizationToken,
      body: body,
      attemptedAt: attemptedAt,
    ));
    if (exception case final exception?) {
      throw exception;
    }
    return result;
  }
}

final class _DeliveryMarkerException implements Exception {
  const _DeliveryMarkerException(this.marker);

  final String marker;

  @override
  String toString() => '_DeliveryMarkerException($marker)';
}
