import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quota_mobile/src/quota_screen.dart';
import 'package:quota_mobile/src/quota_state_source.dart';

void main() {
  testWidgets('renders a fixed window with its countdown', (tester) async {
    await _pump(tester, _source(_encode(_document())));

    expect(find.text('fiveHour'), findsOneWidget);
    expect(find.text('48%'), findsOneWidget);
    expect(find.textContaining('Resets in'), findsOneWidget);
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
}

Future<void> _pump(
  WidgetTester tester,
  QuotaStateSource source, {
  DateTime? now,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: QuotaScreen(
        source: source,
        clock: () => now ?? DateTime.parse('2026-09-03T05:22:00.000Z'),
      ),
    ),
  );
  await tester.pumpAndSettle();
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

Map<String, Object?> _document() {
  return jsonDecode(
    jsonEncode({
      'schemaVersion': 1,
      'generatedAt': '2026-09-03T05:20:00.000Z',
      'providers': [
        {
          'provider': 'claude',
          'observedAt': '2026-09-03T05:13:55.000Z',
          'capture': null,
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
