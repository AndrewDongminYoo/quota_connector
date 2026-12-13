import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/antigravity.dart';
import 'package:quota_connector/src/sqlite_client_state_reader.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late String db, exe;
  late DateTime now;
  setUp(() {
    now = DateTime.utc(2026, 12, 14);
    temp = Directory.systemTemp.createTempSync();
    db = '${temp.path}/state.db';
    exe = '${temp.path}/agy';
  });
  tearDown(() => temp.deleteSync(recursive: true));
  void fake(String script) {
    File(exe).writeAsStringSync(
      '#!/bin/sh\n[ "\$*" = "usage --json" ] || exit 2\nread x && exit 3\n$script\n',
    );
    Process.runSync('chmod', ['+x', exe]);
  }

  Future<int> capture({Duration timeout = const Duration(seconds: 3)}) async {
    final result = await CaptureAntigravityCommand(
      executable: exe,
      clock: () => now,
      timeout: timeout,
    ).run(['--database', db]);
    expect(jsonEncode(result.payload), isNot(contains('PRIVATE')));
    return result.exitCode;
  }

  Map provider() =>
      (const SqliteClientStateReader().read(db, now: now)['providers'] as List)
              .single
          as Map;
  void data(List groups) => fake(
    "echo '${jsonEncode({
      'command': {
        'data': {'groups': groups},
      },
      'conversation_id': 'PRIVATE',
    })}'",
  );
  Map group(String name, List buckets) => {'name': name, 'buckets': buckets};
  test(
    'only normalized Gemini data survives and missing windows stay missing',
    () async {
      data([
        group('Claude and GPT models', [
          {'window': 'weekly', 'remaining_fraction': 1},
        ]),
        group('Gemini Models', [
          {
            'window': '5h',
            'remaining_fraction': 0.25,
            'reset_time': '2026-12-15T00:00:00Z',
          },
          {'window': 'weekly', 'remaining_fraction': 0},
          {'window': 'other', 'remaining_fraction': 1},
        ]),
      ]);
      expect(await capture(), 0);
      final entry = provider();
      expect(entry['provider'], 'antigravity');
      expect(entry.containsKey('accountKey'), false);
      final windows = entry['windows'] as List;
      expect(windows, hasLength(2));
      expect(
        windows.singleWhere((w) => w['key'] == 'gemini:sevenDay'),
        containsPair('usedPercent', 100),
      );
      expect(
        windows.singleWhere((w) => w['key'] == 'gemini:sevenDay')['resetsAt'],
        isNull,
      );
      expect(
        windows.singleWhere(
          (w) => w['key'] == 'gemini:fiveHour',
        )['usedPercent'],
        75,
      );
      final database = sqlite3.open(db, mode: OpenMode.readOnly);
      expect(
        database
            .select('SELECT * FROM antigravity_snapshots')
            .single
            .values
            .join(),
        isNot(contains('PRIVATE')),
      );
      database.close();
      now = now.add(const Duration(minutes: 5));
      data([group('unknown', [])]);
      expect(await capture(), 0);
      expect(provider()['windows'], isEmpty);
    },
  );
  test('rejects invalid responses, missing CLI and timeout safely', () async {
    expect(await capture(), 1);
    expect(provider()['capture']['error'], 'agy_unavailable');
    now = now.add(const Duration(minutes: 1));
    fake('echo PRIVATE');
    expect(await capture(), 1);
    expect(provider()['capture']['error'], 'invalid_response');
    now = now.add(const Duration(minutes: 1));
    data([
      group('Gemini Models', [
        {'window': '5h', 'remaining_fraction': 1.1},
      ]),
    ]);
    expect(await capture(), 1);
    expect(provider()['capture']['error'], 'invalid_response');
    now = now.add(const Duration(minutes: 1));
    fake('exit 1');
    expect(await capture(), 1);
    expect(provider()['capture']['error'], 'agy_failed');
    now = now.add(const Duration(minutes: 1));
    fake('exec sleep 5');
    expect(await capture(timeout: const Duration(milliseconds: 100)), 1);
    expect(provider()['capture']['error'], 'agy_timeout');
    expect(provider()['windows'], isEmpty);
  });
}
