import 'dart:convert';
import 'dart:io';

import 'package:quota_core/quota_core.dart';
import 'package:test/test.dart';

void main() {
  const observedAt = '2026-08-26T01:23:45Z';
  const installationSecret = 'test-installation-secret';

  Map<String, Object?> fixtureEvent() {
    final file = File('test/fixtures/claude_statusline_quota.json');
    return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  }

  test('normalizes quota windows and replaces the raw session identifier', () {
    final snapshot = ClaudeStatuslineSnapshot.parse(
      fixtureEvent(),
      observedAt: DateTime.parse(observedAt),
      installationSecret: utf8.encode(installationSecret),
    );

    expect(snapshot.provider, 'claude');
    expect(
      snapshot.sessionKey,
      'b996ba744b966819aeeea15b27f24c81e47a5a1ef7ef8db19fab81f7dacc17bd',
    );
    expect(snapshot.sessionKey, isNot('session-for-test-only'));
    expect(snapshot.observedAt, DateTime.parse(observedAt));
    expect(snapshot.fiveHour?.usedPercentage, 72.5);
    expect(snapshot.fiveHour?.resetsAt, DateTime.parse('2026-08-26T05:40:00Z'));
    expect(snapshot.sevenDay?.usedPercentage, 43);
    expect(snapshot.sevenDay?.resetsAt, DateTime.parse('2026-08-30T00:00:00Z'));
  });

  test('accepts a status-line event with no quota windows', () {
    final snapshot = ClaudeStatuslineSnapshot.parse(
      {'session_id': 'another-session'},
      observedAt: DateTime.parse(observedAt),
      installationSecret: utf8.encode(installationSecret),
    );

    expect(snapshot.fiveHour, isNull);
    expect(snapshot.sevenDay, isNull);
  });

  test('accepts a seven-day window that arrives without a five-hour one', () {
    final snapshot = ClaudeStatuslineSnapshot.parse(
      {
        'session_id': 'another-session',
        'rate_limits': {
          'seven_day': {'used_percentage': 43, 'resets_at': 1788048000},
        },
      },
      observedAt: DateTime.parse(observedAt),
      installationSecret: utf8.encode(installationSecret),
    );

    expect(snapshot.fiveHour, isNull);
    expect(snapshot.sevenDay?.usedPercentage, 43);
    expect(snapshot.sevenDay?.resetsAt, DateTime.parse('2026-08-30T00:00:00Z'));
  });

  test('rejects an out-of-range quota percentage', () {
    expect(
      () => ClaudeStatuslineSnapshot.parse(
        {
          'session_id': 'another-session',
          'rate_limits': {
            'five_hour': {'used_percentage': 100.1},
          },
        },
        observedAt: DateTime.parse(observedAt),
        installationSecret: utf8.encode(installationSecret),
      ),
      throwsFormatException,
    );
  });
}
