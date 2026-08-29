import 'dart:convert';
import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:test/test.dart';

void main() {
  final observedAt = DateTime.parse('2026-08-27T00:00:00Z');

  Map<String, Object?> fixtureResult() {
    final file = File('test/fixtures/codex_rate_limits_read_sanitized.json');
    return Map<String, Object?>.from(
      jsonDecode(file.readAsStringSync()) as Map,
    );
  }

  CodexRateLimitsSnapshot parse(Map<String, Object?> result) {
    return CodexRateLimitsSnapshot.parse(
      result,
      observedAt: observedAt,
      sourceVersion: '0.150.0',
    );
  }

  test('parses every map bucket and preserves slots, durations, and unknown fields', () {
    final snapshot = parse(fixtureResult());

    expect(snapshot.captureStatus, CodexRateLimitsCaptureStatus.complete);
    expect(snapshot.errorCategory, isNull);
    expect(snapshot.windows, hasLength(4));
    expect(
      snapshot.windows
          .map(
            (window) => (
              window.bucketKey,
              window.windowSlot,
              window.windowDurationMins,
            ),
          )
          .toList(),
      [
        ('codex', QuotaWindowSlot.primary, 15),
        ('codex', QuotaWindowSlot.secondary, 60),
        ('codex_other', QuotaWindowSlot.primary, 10080),
        ('codex_third', QuotaWindowSlot.primary, 300),
      ],
    );

    final first = snapshot.windows.first;
    expect(first.provider, 'codex');
    expect(first.limitId, 'codex');
    expect(first.limitName, 'Codex');
    expect(first.usedPercent, 12);
    expect(first.resetsAt, DateTime.parse('2026-08-27T01:00:00Z'));
    expect(first.observedAt, observedAt);
    expect(first.sourceVersion, '0.150.0');

    final weeklyPrimary = snapshot.windows[2];
    expect(weeklyPrimary.windowSlot, QuotaWindowSlot.primary);
    expect(weeklyPrimary.windowDurationMins, 10080);
    expect(weeklyPrimary.usedPercent, 101);
    expect(weeklyPrimary.resetsAt, DateTime.parse('2026-09-03T01:00:00Z'));
  });

  test(
    'uses the fallback bucket and preserves a null limit ID and metadata',
    () {
      final snapshot = parse({
        'rateLimitsByLimitId': null,
        'rateLimits': {
          'limitId': null,
          'limitName': null,
          'primary': {
            'usedPercent': 50,
            'windowDurationMins': null,
            'resetsAt': null,
          },
          'secondary': null,
        },
      });

      expect(snapshot.windows, hasLength(1));
      final window = snapshot.windows.single;
      expect(window.bucketKey, '@fallback');
      expect(window.limitId, isNull);
      expect(window.limitName, isNull);
      expect(window.windowSlot, QuotaWindowSlot.primary);
      expect(window.usedPercent, 50);
      expect(window.windowDurationMins, isNull);
      expect(window.resetsAt, isNull);
    },
  );

  test('uses the required fallback bucket when the map is empty', () {
    final snapshot = parse({
      'rateLimitsByLimitId': <String, Object?>{},
      'rateLimits': {
        'limitId': 'fallback_bucket',
        'limitName': 'Fallback',
        'primary': null,
        'secondary': {
          'usedPercent': 8,
          'windowDurationMins': 30,
          'resetsAt': 1787796000,
        },
      },
    });

    expect(snapshot.captureStatus, CodexRateLimitsCaptureStatus.complete);
    expect(snapshot.errorCategory, isNull);
    expect(snapshot.windows, hasLength(1));
    final window = snapshot.windows.single;
    expect(window.bucketKey, 'fallback_bucket');
    expect(window.limitId, 'fallback_bucket');
    expect(window.windowSlot, QuotaWindowSlot.secondary);
  });

  test('uses a valid fallback bucket when the multi-bucket map is invalid', () {
    final snapshot = parse({
      'rateLimits': {
        'limitId': 'codex',
        'limitName': 'Codex',
        'primary': {
          'usedPercent': 32,
          'windowDurationMins': 15,
          'resetsAt': 1787792400,
        },
        'secondary': null,
      },
      'rateLimitsByLimitId': {'codex': 'incompatible'},
    });

    expect(snapshot.captureStatus, CodexRateLimitsCaptureStatus.degraded);
    expect(snapshot.errorCategory, 'codex_multi_bucket_contract_invalid');
    expect(snapshot.windows, hasLength(1));
    final window = snapshot.windows.single;
    expect(window.bucketKey, 'codex');
    expect(window.usedPercent, 32);
    expect(window.windowSlot, QuotaWindowSlot.primary);
  });

  test('returns zero rows only when every selected window is null', () {
    final snapshot = parse({
      'rateLimits': {'limitId': null, 'primary': null, 'secondary': null},
      'rateLimitsByLimitId': {
        'codex': {'limitId': 'codex', 'primary': null, 'secondary': null},
      },
    });

    expect(snapshot.windows, isEmpty);
  });

  test('requires the fallback bucket even when the map is non-empty', () {
    expect(
      () => parse({
        'rateLimitsByLimitId': {
          'codex': {'limitId': 'codex', 'primary': null, 'secondary': null},
        },
      }),
      throwsFormatException,
    );
  });

  test('validates the required fallback before selecting map buckets', () {
    expect(
      () => parse({
        'rateLimits': {'limitId': 7},
        'rateLimitsByLimitId': {
          'codex': {
            'limitId': 'codex',
            'primary': {
              'usedPercent': 1,
              'windowDurationMins': 15,
              'resetsAt': 1787792400,
            },
            'secondary': null,
          },
        },
      }),
      throwsFormatException,
    );
  });

  test('rejects a map key that differs from the non-null limit ID', () {
    expect(
      () => parse({
        'rateLimits': {'limitId': 'codex', 'primary': null, 'secondary': null},
        'rateLimitsByLimitId': {
          'codex_other': {
            'limitId': 'codex',
            'primary': {
              'usedPercent': 1,
              'windowDurationMins': 15,
              'resetsAt': 1787792400,
            },
            'secondary': null,
          },
        },
      }),
      throwsFormatException,
    );
  });

  test('preserves a null map-bucket limit ID without replacing it', () {
    final snapshot = parse({
      'rateLimits': {'limitId': null, 'primary': null, 'secondary': null},
      'rateLimitsByLimitId': {
        'opaque_bucket': {
          'limitId': null,
          'primary': {
            'usedPercent': 9,
            'windowDurationMins': 15,
            'resetsAt': null,
          },
          'secondary': null,
        },
      },
    });

    expect(snapshot.windows.single.bucketKey, 'opaque_bucket');
    expect(snapshot.windows.single.limitId, isNull);
  });

  test(
    'rejects non-numeric, non-finite, and non-integral used percentages',
    () {
      for (final invalidValue in <Object>[
        '12',
        12.5,
        double.nan,
        double.infinity,
      ]) {
        expect(
          () => parse(_fallbackWithWindow(usedPercent: invalidValue)),
          throwsFormatException,
          reason: 'accepted $invalidValue',
        );
      }
    },
  );

  test('does not clamp a finite used percentage above 100', () {
    final snapshot = parse(_fallbackWithWindow(usedPercent: 101));

    expect(snapshot.windows.single.usedPercent, 101.0);
  });

  test('rejects non-positive and non-integral window durations', () {
    for (final invalidValue in <num>[0, -1, 1.5]) {
      expect(
        () => parse(
          _fallbackWithWindow(
            usedPercent: 12,
            windowDurationMins: invalidValue,
          ),
        ),
        throwsFormatException,
        reason: 'accepted $invalidValue',
      );
    }
  });

  test('rejects a non-integral reset timestamp', () {
    expect(
      () => parse(_fallbackWithWindow(usedPercent: 12, resetsAt: 1787792400.5)),
      throwsFormatException,
    );
  });
}

Map<String, Object?> _fallbackWithWindow({
  required Object usedPercent,
  Object? windowDurationMins = 15,
  Object? resetsAt = 1787792400,
}) {
  return {
    'rateLimits': {
      'limitId': 'codex',
      'primary': {
        'usedPercent': usedPercent,
        'windowDurationMins': windowDurationMins,
        'resetsAt': resetsAt,
      },
      'secondary': null,
    },
  };
}
