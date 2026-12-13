import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quota_mobile/src/push_registration.dart';
import 'package:quota_mobile/src/quota_screen.dart';
import 'package:quota_mobile/src/quota_state_source.dart';

void main() {
  testWidgets('renders a fixed window with its countdown', (tester) async {
    await _pump(tester, _source(_encode(_document())));

    expect(find.text('fiveHour'), findsOneWidget);
    expect(find.text('48%'), findsOneWidget);
    expect(find.textContaining('Resets in'), findsOneWidget);
    expect(find.text('Antigravity'), findsNothing);
  });

  testWidgets('shows Gemini remaining balances beside existing providers', (
    tester,
  ) async {
    final document = _document();
    (document['providers']! as List).insert(
      0,
      _antigravity([
        _antigravityWindow('claude:sevenDay', 67),
        _antigravityWindow('gemini:fiveHour', 100),
        _antigravityWindow('gemini:sevenDay', 25, fixed: true),
      ]),
    );
    await _pump(tester, _source(_encode(document)));

    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Gemini weekly'), findsOneWidget);
    expect(find.text('75% remaining'), findsOneWidget);
    expect(find.text('Gemini five-hour'), findsOneWidget);
    expect(find.text('0% remaining'), findsOneWidget);
    expect(find.text('claude:sevenDay'), findsNothing);
    expect(find.text('33% remaining'), findsNothing);
    expect(find.textContaining('Resets in'), findsNWidgets(2));
    expect(find.text('claude'), findsOneWidget);
    expect(find.text('codex'), findsOneWidget);
  });

  testWidgets('shows a Gemini window with no reset as unknown', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final document = _document()
      ..['providers'] = [
        _antigravity([
          _antigravityWindow('claude:sevenDay', 20),
          _antigravityWindow('gemini:fiveHour', 50),
        ]),
      ];
    await _pump(tester, _source(_encode(document)));

    expect(find.text('Gemini weekly'), findsNothing);
    expect(find.text('50% remaining'), findsOneWidget);
    expect(find.textContaining('Resets in'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports when the Antigravity entry has no Gemini windows', (
    tester,
  ) async {
    final document = _document()..['providers'] = [_antigravity([])];
    await _pump(tester, _source(_encode(document)));

    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Gemini quota unavailable.'), findsOneWidget);
    expect(find.textContaining('% remaining'), findsNothing);
  });

  testWidgets('gives a sliding window no countdown', (tester) async {
    await _pump(tester, _source(_encode(_document())));

    expect(find.text('codex_second:primary'), findsOneWidget);
    expect(find.textContaining('not a deadline'), findsOneWidget);
    // The sliding window's reset time is five hours out; nothing may present it
    // as a countdown, and only the fixed window may show one at all.
    expect(find.textContaining('Resets in'), findsOneWidget);
  });

  testWidgets('leads with an exhaustion time when one is named', (
    tester,
  ) async {
    final document = _document();
    _firstWindow(document)['projection'] = {
      'usedPercentAtReset': 100,
      'exhaustedAt': '2026-09-03T06:40:00.000Z',
      'sampleCount': 33,
    };

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Runs out'), findsOneWidget);
  });

  testWidgets('states why a projection was withheld', (tester) async {
    final document = _document();
    _firstWindow(document)['projection'] = {
      'usedPercentAtReset': null,
      'exhaustedAt': null,
      'sampleCount': 2,
    };

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Not enough history'), findsOneWidget);
    expect(find.textContaining('2 observations'), findsOneWidget);
    expect(find.textContaining('no deadline'), findsOneWidget);
  });

  testWidgets('says a passed reset time has passed', (tester) async {
    // A document old enough that its window has since turned over. Clamping
    // the negative duration would render two hours ago as "under a minute",
    // presenting a past event as imminent.
    await _pump(
      tester,
      _source(_encode(_document())),
      now: DateTime.parse('2026-09-03T09:20:00.000Z'),
    );

    expect(find.textContaining('reset time has passed'), findsOneWidget);
    expect(find.textContaining('Resets in'), findsNothing);
  });

  testWidgets('says a passed exhaustion time has passed', (tester) async {
    final document = _document();
    _firstWindow(document)['projection'] = {
      'usedPercentAtReset': 100,
      'exhaustedAt': '2026-09-03T05:00:00.000Z',
      'sampleCount': 33,
    };

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('was projected to run out'), findsOneWidget);
    expect(find.textContaining('Runs out in'), findsNothing);
  });

  testWidgets('reports a stale document with its age', (tester) async {
    await _pump(
      tester,
      _source(_encode(_document())),
      now: DateTime.parse('2026-09-03T06:20:00.000Z'),
    );

    expect(find.textContaining('stopped reporting'), findsOneWidget);
    expect(find.textContaining('1h'), findsWidgets);
  });

  testWidgets('does not call a fresh document stale', (tester) async {
    await _pump(tester, _source(_encode(_document())));

    expect(find.textContaining('stopped reporting'), findsNothing);
  });

  testWidgets('reports a failing capture apart from staleness', (tester) async {
    final document = _document();
    (document['providers']! as List)[1]['capture'] = {
      'status': 'failed',
      'error': 'codex_version_timed_out',
    };

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Capture failing'), findsOneWidget);
    expect(find.textContaining('codex_version_timed_out'), findsOneWidget);
    expect(find.textContaining('stopped reporting'), findsNothing);
  });

  testWidgets('names the degraded components', (tester) async {
    final document = _document();
    _codex(document)['capture'] = {
      'status': 'failed',
      'error': 'app_server_rate_limits_read_failed',
    };
    _codex(document)['service'] = _service(
      components: [
        {'name': 'Codex API', 'status': 'degraded_performance'},
        {'name': 'CLI', 'status': 'operational'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(
      find.textContaining('Codex API: degraded performance'),
      findsOneWidget,
    );
    expect(find.textContaining('CLI'), findsNothing);
    expect(find.textContaining('failure is on this Mac'), findsNothing);
  });

  testWidgets('points at the Mac when the provider reports no problem', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['capture'] = {
      'status': 'failed',
      'error': 'app_server_rate_limits_read_failed',
    };
    _codex(document)['service'] = _service(
      components: [
        {'name': 'Codex API', 'status': 'operational'},
        {'name': 'CLI', 'status': 'operational'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('failure is on this Mac'), findsOneWidget);
    expect(find.textContaining('Capture failing'), findsOneWidget);
  });

  testWidgets('says nothing when capture and provider are both fine', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(
      components: [
        {'name': 'Codex API', 'status': 'operational'},
        {'name': 'CLI', 'status': 'operational'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('provider reports'), findsNothing);
    expect(find.textContaining('Provider status'), findsNothing);
  });

  testWidgets('reports a failed status poll with its category', (tester) async {
    final document = _document();
    _codex(document)['service'] = _service(
      poll: {'status': 'failed', 'error': 'status_feed_unreachable'},
      components: [],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('could not be read'), findsOneWidget);
    expect(find.textContaining('status_feed_unreachable'), findsOneWidget);
  });

  testWidgets('reports a stale status poll before anything else', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(
      observedAt: '2026-09-03T04:00:00.000Z',
      components: [
        {'name': 'Codex API', 'status': 'major_outage'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Provider status is'), findsOneWidget);
    expect(find.textContaining('1h 22m old'), findsOneWidget);
    expect(find.textContaining('major outage'), findsNothing);
  });

  testWidgets('shows an unlisted status as the provider wrote it', (
    tester,
  ) async {
    final document = _document();
    _codex(document)['service'] = _service(
      components: [
        {'name': 'Codex API', 'status': 'brownout'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Codex API: brownout'), findsOneWidget);
  });

  testWidgets(
    'renders a degraded poll by its components, without a line of its own',
    (tester) async {
      final document = _document();
      _codex(document)['service'] = _service(
        poll: {'status': 'degraded', 'error': 'watched_component_missing'},
        components: [
          {'name': 'Codex API', 'status': 'major_outage'},
        ],
      );

      await _pump(tester, _source(_encode(document)));

      expect(find.textContaining('Codex API: major outage'), findsOneWidget);
      expect(find.textContaining('watched_component_missing'), findsNothing);
    },
  );

  testWidgets('renders a Claude service line without a capture', (
    tester,
  ) async {
    final document = _document();
    _claude(document)['service'] = _service(
      components: [
        {'name': 'Claude Code', 'status': 'partial_outage'},
      ],
    );

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('Claude Code: partial outage'), findsOneWidget);
  });

  testWidgets('refuses a schema version it does not know', (tester) async {
    final document = _document()..['schemaVersion'] = 7;

    await _pump(tester, _source(_encode(document)));

    expect(find.textContaining('too old'), findsOneWidget);
    expect(find.textContaining('version 7'), findsOneWidget);
  });

  testWidgets('reports an absent document rather than an error', (
    tester,
  ) async {
    await _pump(tester, _source(null));

    expect(find.textContaining('Nothing exported yet'), findsOneWidget);
  });

  testWidgets('reports an unreadable document', (tester) async {
    await _pump(tester, _source('{not json'));

    expect(find.textContaining('could not be read'), findsOneWidget);
  });

  testWidgets(
    'keeps quota rendering when the outage alert section is present',
    (tester) async {
      await _pump(
        tester,
        _source(_encode(_document())),
        pushRegistrationClient: _FakePushRegistrationClient(),
      );

      expect(find.text('Outage alerts'), findsOneWidget);
      expect(find.text('fiveHour'), findsOneWidget);
      expect(find.text('48%'), findsOneWidget);
    },
  );
}

Future<void> _pump(
  WidgetTester tester,
  QuotaStateSource source, {
  DateTime? now,
  PushRegistrationClient? pushRegistrationClient,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: QuotaScreen(
        source: source,
        clock: () => now ?? DateTime.parse('2026-09-03T05:22:00.000Z'),
        pushRegistrationClient: pushRegistrationClient,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final class _FakePushRegistrationClient implements PushRegistrationClient {
  @override
  Future<PushRegistrationState> enable() async =>
      const PushRegistrationState.unavailable();

  @override
  Future<PushRegistrationState> getStatus() async =>
      const PushRegistrationState.unavailable();
}

/// Serves one document, or nothing when [contents] is null.
QuotaStateSource _source(String? contents) => _FakeSource(contents);

final class _FakeSource implements QuotaStateSource {
  const _FakeSource(this._contents);

  final String? _contents;

  @override
  Future<String?> read() async => _contents;
}

String _encode(Map<String, Object?> document) => jsonEncode(document);

Map<String, Object?> _firstWindow(Map<String, Object?> document) {
  final providers = document['providers']! as List;
  final windows = (providers.first as Map)['windows']! as List;
  return windows.first as Map<String, Object?>;
}

Map<String, Object?> _claude(Map<String, Object?> document) =>
    (document['providers']! as List)[0] as Map<String, Object?>;

Map<String, Object?> _codex(Map<String, Object?> document) =>
    (document['providers']! as List)[1] as Map<String, Object?>;

Map<String, Object?> _antigravity(List<Map<String, Object?>> windows) => {
  'provider': 'antigravity',
  'source': 'agy',
  'observedAt': '2026-09-03T05:20:00.000Z',
  'capture': null,
  'service': null,
  'windows': windows,
};

Map<String, Object?> _antigravityWindow(
  String key,
  double usedPercent, {
  bool fixed = false,
}) => {
  'key': key,
  'usedPercent': usedPercent,
  'resetsAt': fixed ? '2026-09-04T06:00:00.000Z' : null,
  'boundary': fixed ? 'fixed' : 'unknown',
  'projection': {
    'usedPercentAtReset': null,
    'exhaustedAt': null,
    'sampleCount': 1,
  },
};

/// A service entry observed two minutes before the default clock.
Map<String, Object?> _service({
  String observedAt = '2026-09-03T05:20:00.000Z',
  Map<String, Object?> poll = const {'status': 'complete', 'error': null},
  required List<Map<String, Object?>> components,
}) {
  return {'observedAt': observedAt, 'poll': poll, 'components': components};
}

Map<String, Object?> _document() {
  return jsonDecode(
    jsonEncode({
      'schemaVersion': 2,
      'generatedAt': '2026-09-03T05:20:00.000Z',
      'providers': [
        {
          'provider': 'claude',
          'observedAt': '2026-09-03T05:13:55.000Z',
          'capture': null,
          'service': null,
          'windows': [
            {
              'key': 'fiveHour',
              'usedPercent': 48,
              'resetsAt': '2026-09-03T07:20:00.000Z',
              'boundary': 'fixed',
              'projection': {
                'usedPercentAtReset': 74.6,
                'exhaustedAt': null,
                'sampleCount': 12,
              },
            },
          ],
        },
        {
          'provider': 'codex',
          'observedAt': '2026-09-03T05:13:55.000Z',
          'capture': {'status': 'complete', 'error': null},
          'service': null,
          'windows': [
            {
              'key': 'codex_second:primary',
              'usedPercent': 0,
              'resetsAt': '2026-09-03T10:13:55.000Z',
              'boundary': 'sliding',
              'projection': {
                'usedPercentAtReset': null,
                'exhaustedAt': null,
                'sampleCount': 277,
              },
            },
          ],
        },
      ],
    }),
  ) as Map<String, Object?>;
}
