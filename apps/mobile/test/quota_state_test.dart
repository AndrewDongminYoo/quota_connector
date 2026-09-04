import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quota_mobile/src/quota_state.dart';

void main() {
  test('parses a document into its providers and windows', () {
    final state = QuotaState.parse(_encode(_document()));

    expect(state.schemaVersion, 2);
    expect(state.generatedAt, DateTime.parse('2026-09-03T05:20:00.000Z'));
    expect(state.providers.map((p) => p.provider), ['claude', 'codex']);

    final claude = state.providers.first;
    expect(claude.capture, isNull);
    expect(claude.windows.single.key, 'fiveHour');
    expect(claude.windows.single.usedPercent, 48);
    expect(claude.windows.single.boundary, QuotaBoundary.fixed);
    expect(claude.windows.single.projection.usedPercentAtReset, 74.6);
    expect(claude.windows.single.projection.exhaustedAt, isNull);
    expect(claude.windows.single.projection.sampleCount, 12);

    final codex = state.providers.last;
    expect(codex.capture?.status, 'complete');
    expect(codex.capture?.error, isNull);
    expect(codex.windows.single.boundary, QuotaBoundary.sliding);
    expect(codex.windows.single.projection.isWithheld, isTrue);
  });

  test('refuses a schema version it does not know', () {
    final document = _document()..['schemaVersion'] = 3;

    expect(
      () => QuotaState.parse(_encode(document)),
      throwsA(
        isA<UnsupportedQuotaSchema>()
            .having((e) => e.documentVersion, 'documentVersion', 3)
            .having((e) => e.supportedVersion, 'supportedVersion', 2),
      ),
    );
  });

  test('refuses the previous schema version', () {
    final document = _document()..['schemaVersion'] = 1;

    expect(
      () => QuotaState.parse(_encode(document)),
      throwsA(
        isA<UnsupportedQuotaSchema>()
            .having((error) => error.documentVersion, 'documentVersion', 1)
            .having((error) => error.supportedVersion, 'supportedVersion', 2),
      ),
    );
  });

  test('parses service with its poll and components', () {
    final document = _document();
    (document['providers']! as List)[1]['service'] = {
      'observedAt': '2026-09-03T05:15:00.000Z',
      'poll': {'status': 'complete', 'error': null},
      'components': [
        {'name': 'Codex API', 'status': 'degraded_performance'},
        {'name': 'CLI', 'status': 'operational'},
      ],
    };

    final state = QuotaState.parse(_encode(document));
    final service = state.providers[1].service!;

    expect(service.observedAt, DateTime.parse('2026-09-03T05:15:00.000Z'));
    expect(service.poll.isHealthy, isTrue);
    expect(service.components.map((component) => component.name), [
      'Codex API',
      'CLI',
    ]);
    expect(service.components.first.isOperational, isFalse);
    expect(service.components.last.isOperational, isTrue);
    expect(
      service.isStaleAt(DateTime.parse('2026-09-03T05:22:00.000Z')),
      isFalse,
    );
    expect(
      service.isStaleAt(DateTime.parse('2026-09-03T05:26:00.000Z')),
      isTrue,
    );
  });

  test('parses a null service', () {
    final state = QuotaState.parse(_encode(_document()));

    expect(state.providers.first.service, isNull);
  });

  test('rejects a service whose components lack a status', () {
    final document = _document();
    (document['providers']! as List)[1]['service'] = {
      'observedAt': '2026-09-03T05:15:00.000Z',
      'poll': {'status': 'complete', 'error': null},
      'components': [
        {'name': 'Codex API'},
      ],
    };

    expect(() => QuotaState.parse(_encode(document)), throwsFormatException);
  });

  test('reports malformed JSON as unreadable', () {
    expect(
      () => QuotaState.parse('{not json'),
      throwsA(isA<FormatException>()),
    );
  });

  test('reports a missing required field as unreadable', () {
    final document = _document()..remove('generatedAt');

    expect(
      () => QuotaState.parse(_encode(document)),
      throwsA(isA<FormatException>()),
    );
  });

  test('reports an unknown boundary as unreadable', () {
    final document = _document();
    _firstWindow(document)['boundary'] = 'drifting';

    expect(
      () => QuotaState.parse(_encode(document)),
      throwsA(isA<FormatException>()),
    );
  });

  test('calls a document older than the threshold stale', () {
    final state = QuotaState.parse(_encode(_document()));
    final generatedAt = DateTime.parse('2026-09-03T05:20:00.000Z');

    expect(
      state.isStaleAt(generatedAt.add(const Duration(minutes: 9))),
      isFalse,
    );
    expect(
      state.isStaleAt(generatedAt.add(const Duration(minutes: 11))),
      isTrue,
    );
  });

  test('reports a capture that is not complete', () {
    final document = _document();
    (document['providers']! as List)[1]['capture'] = {
      'status': 'failed',
      'error': 'codex_version_timed_out',
    };

    final state = QuotaState.parse(_encode(document));
    final codex = state.providers.last;

    expect(codex.capture!.isHealthy, isFalse);
    expect(codex.capture!.error, 'codex_version_timed_out');
  });

  test('names why a projection was withheld', () {
    final state = QuotaState.parse(_encode(_document()));

    final sliding = state.providers.last.windows.single.projection;
    expect(sliding.isWithheld, isTrue);
    expect(sliding.sampleCount, 277);

    final present = state.providers.first.windows.single.projection;
    expect(present.isWithheld, isFalse);
  });

  test('carries an exhaustion time when the document names one', () {
    final document = _document();
    _firstWindow(document)['projection'] = {
      'usedPercentAtReset': 100,
      'exhaustedAt': '2026-09-03T06:40:00.000Z',
      'sampleCount': 33,
    };

    final state = QuotaState.parse(_encode(document));
    final projection = state.providers.first.windows.single.projection;

    expect(projection.exhaustedAt, DateTime.parse('2026-09-03T06:40:00.000Z'));
    expect(projection.usedPercentAtReset, 100);
  });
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
