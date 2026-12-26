import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/capture_claude_usage_command.dart';
import 'package:quota_connector/src/export_state_command.dart';
import 'package:quota_connector/src/ingest_claude_statusline_command.dart';
import 'package:quota_connector/src/inspect_latest_command.dart';
import 'package:quota_connector/src/inspect_resets_command.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _session = 'PRIVATE-session';
const _user = 'PRIVATE-user';
const _organization = 'PRIVATE-organization';
const _arguments =
    '-p|/usage|--output-format|stream-json|--verbose|'
    '--no-session-persistence|--safe-mode|--strict-mcp-config|--tools||';

void main() {
  late Directory temp;
  late String database;
  late String executable;
  late File login;
  late File starts;
  late DateTime now;
  late Map<String, String> environment;

  setUp(() {
    now = DateTime.utc(2026, 12, 26, 3);
    temp = Directory.systemTemp.createTempSync('claude-usage-PRIVATE-');
    database = '${temp.path}/state.db';
    executable = '${temp.path}/claude';
    login = File('${temp.path}/.claude.json');
    starts = File('${temp.path}/starts');
    environment = {'HOME': temp.path, 'PATH': '/usr/bin:/bin'};
  });
  tearDown(() => temp.deleteSync(recursive: true));

  String loginJson([String user = _user]) => jsonEncode({
    'oauthAccount': {
      'accountUuid': user,
      'organizationUuid': _organization,
      'emailAddress': 'PRIVATE@example.com',
    },
  });

  void signIn() => login.writeAsStringSync(loginJson());

  void fake(String script) {
    File(executable).writeAsStringSync('''
#!/bin/sh
printf '%s|' "\$@" >> '${starts.path}'
echo >> '${starts.path}'
pwd > '${temp.path}/cwd'
env > '${temp.path}/env'
read line && exit 3
$script
''');
    Process.runSync('chmod', ['+x', executable]);
  }

  void output(List<Object?> messages, {String then = ''}) {
    final file = File('${temp.path}/output')
      ..writeAsStringSync('${messages.map(jsonEncode).join('\n')}\n');
    fake("cat '${file.path}'\n$then");
  }

  List<Object?> report(Object? usage, {String session = _session}) => [
    {'type': 'system', 'subtype': 'init', 'session_id': session, 'cwd': '/P'},
    {'type': 'assistant', 'usage_report': usage},
    {'type': 'result', 'num_turns': 0},
  ];

  void limits(Object? rows, {String session = _session, String then = ''}) =>
      output(
        report({
          'session': {'total_cost_usd': 0},
          'rate_limits': {'limits': rows},
        }, session: session),
        then: then,
      );

  Map<String, Object?> row(String kind, Object? percent, [Object? resetsAt]) =>
      {'kind': kind, 'percent': percent, 'resets_at': resetsAt, 'extra': 1};

  // The two resets fall on either side of the whole second.
  final bothWindows = [
    row('session', 25, '2026-12-26T07:59:59.943648+00:00'),
    row('weekly_all', 50.5, '2026-12-30T09:00:00.120000+09:00'),
    row('weekly_scoped', 'invalid', 'invalid'),
    row('weekly_scoped', 1),
    row('future_kind', null),
  ];

  Future<Map<String, Object>> capture({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final result = await CaptureClaudeUsageCommand(
      executable: executable,
      environment: environment,
      clock: () => now,
      timeout: timeout,
      terminateGrace: const Duration(milliseconds: 200),
    ).run(['--database', database]);
    expect(result.exitCode, result.payload['accepted'] == true ? 0 : 1);
    expect(jsonEncode(result.payload), isNot(contains('PRIVATE')));
    if (File(database).existsSync()) {
      expect(
        latin1.decode(File(database).readAsBytesSync()),
        isNot(contains('PRIVATE')),
      );
    }
    return result.payload;
  }

  Future<Map<String, Object>> ingest({
    String user = _user,
    String session = 'interactive',
    int fiveHourUsed = 25,
    int fiveHour = 1798272000,
    int weekly = 1798588800,
    DateTime? at,
  }) async {
    final result = await const IngestClaudeStatuslineCommand().run(
      arguments: [
        '--database',
        database,
        '--observed-at',
        (at ?? now).toIso8601String(),
      ],
      standardInput: jsonEncode({
        'session_id': session,
        'account_uuid': user,
        'organization_uuid': _organization,
        'rate_limits': {
          'five_hour': {'used_percentage': fiveHourUsed, 'resets_at': fiveHour},
          'seven_day': {'used_percentage': 50.5, 'resets_at': weekly},
        },
      }),
    );
    return result.payload;
  }

  List<Map<String, Object?>> select(String sql) {
    final db = sqlite3.open(database, mode: OpenMode.readOnly);
    try {
      return [
        for (final row in db.select(sql)) {...row},
      ];
    } finally {
      db.close();
    }
  }

  List<Map<String, Object?>> snapshots() =>
      select('SELECT * FROM quota_snapshots ORDER BY id');
  List<Map<String, Object?>> attempts() =>
      select('SELECT * FROM claude_usage_capture_attempts ORDER BY id');
  int startCount() => starts.existsSync() ? starts.readAsLinesSync().length : 0;

  const stored = {'accepted': true, 'provider': 'claude'};
  const skipped = {'accepted': true, 'provider': 'claude', 'skipped': true};

  Future<void> expectFailure(
    String category, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    expect(await capture(timeout: timeout), {
      'accepted': false,
      'error': category,
    });
    expect(snapshots(), isEmpty);
    expect(attempts().single, {
      'id': 1,
      'observed_at_ms': now.millisecondsSinceEpoch,
      'status': 'failed',
      'error_category': category,
    });
  }

  test('stores the same account and resets as the status-line path', () async {
    signIn();
    limits(bothWindows);
    expect(await capture(), stored);
    now = now.add(const Duration(minutes: 5));
    expect(await ingest(), stored);

    final [backup, statusline] = snapshots();
    expect(backup['account_key'], isNotNull);
    for (final column in [
      'account_key',
      'five_hour_used_percentage',
      'five_hour_resets_at_ms',
      'seven_day_used_percentage',
      'seven_day_resets_at_ms',
    ]) {
      expect(backup[column], statusline[column], reason: column);
    }
    expect(attempts().single['status'], 'stored');
    expect(attempts().single['error_category'], isNull);
  });

  test('starts one claude with fixed arguments outside any project', () async {
    signIn();
    environment.addAll({
      'ANTHROPIC_API_KEY': 'other',
      'ANTHROPIC_AUTH_TOKEN': 'other',
      'CLAUDE_CODE_OAUTH_TOKEN': 'other',
    });
    limits(bothWindows);
    expect(await capture(), stored);
    expect(starts.readAsLinesSync(), [_arguments]);
    // Not the temporary directory, because TMPDIR can be inside a project.
    expect(File('${temp.path}/cwd').readAsStringSync().trim(), '/');
    final childEnvironment = File('${temp.path}/env').readAsStringSync();
    expect(childEnvironment, contains('HOME=${temp.path}'));
    expect(childEnvironment, isNot(contains('=other')));
  });

  test('passes only the listed environment variables to claude', () async {
    signIn();
    final passed = {
      ...environment,
      'CLAUDE_CODE_CERT_STORE': 'system',
      'CLAUDE_CONFIG_DIR': temp.path,
      'HTTPS_PROXY': 'http://proxy.example:8080',
      'HTTP_PROXY': 'http://proxy.example:8080',
      'NODE_EXTRA_CA_CERTS': '/etc/extra.pem',
      'NO_PROXY': 'localhost',
      'USER': 'someone',
      'http_proxy': 'http://proxy.example:8080',
      'https_proxy': 'http://proxy.example:8080',
      'no_proxy': 'localhost',
    };
    environment = {
      ...passed,
      'ANTHROPIC_API_KEY': 'other',
      'ANTHROPIC_BASE_URL': 'other',
      'CLAUDE_CODE_OAUTH_REFRESH_TOKEN': 'other',
      'CLAUDE_PROJECT_DIR': '/caller/project',
      'INIT_CWD': '/caller/project',
      'OLDPWD': '/caller/old',
      'PWD': '/caller/project',
      'TMPDIR': '/caller/project/tmp',
      'UNKNOWN': 'other',
    };
    limits(bothWindows);
    // A shell changes its environment at startup, so Perl reads the inherited
    // values.
    File(executable).renameSync('$executable.sh');
    File(executable).writeAsStringSync('''
#!/usr/bin/perl
open(my \$file, '>', '${temp.path}/inherited') or die;
print \$file "\$_=\$ENV{\$_}\\n" for keys %ENV;
close(\$file);
exec('/bin/sh', '$executable.sh', \@ARGV);
''');
    Process.runSync('chmod', ['+x', executable]);

    expect(await capture(), stored);
    final inherited = File('${temp.path}/inherited').readAsLinesSync().where(
      // macOS adds this variable to a process that Perl starts from a script.
      (line) => !line.startsWith('__CF_USER_TEXT_ENCODING='),
    );
    expect(
      inherited,
      unorderedEquals([
        for (final MapEntry(:key, :value) in passed.entries) '$key=$value',
      ]),
    );
  });

  test('skips a fresh observation until it is 30 minutes old', () async {
    signIn();
    limits(bothWindows);
    await ingest();
    now = now.add(const Duration(minutes: 29, seconds: 59));
    expect(await capture(), skipped);
    expect(startCount(), 0);
    expect(
      select("SELECT name FROM sqlite_master WHERE name LIKE '%usage%'"),
      isEmpty,
    );

    now = now.add(const Duration(seconds: 1));
    expect(await capture(), stored);
    expect(startCount(), 1);
    expect(snapshots(), hasLength(2));
  });

  test('ignores a fresh observation of another account', () async {
    signIn();
    limits(bothWindows);
    await ingest(user: 'other');
    expect(await capture(), stored);
    expect(startCount(), 1);
  });

  test('a missing login starts and stores nothing', () async {
    limits(bothWindows);
    for (final content in [
      null,
      'not json',
      '[]',
      '{"oauthAccount":null}',
      '{"oauthAccount":{"accountUuid":"PRIVATE"}}',
      '{"oauthAccount":{"accountUuid":"","organizationUuid":"PRIVATE"}}',
    ]) {
      if (content != null) login.writeAsStringSync(content);
      expect(await capture(), {
        'accepted': false,
        'error': 'claude_login_missing',
      });
    }
    environment.remove('HOME');
    signIn();
    expect((await capture())['error'], 'claude_login_missing');
    expect(startCount(), 0);
    expect(File(database).existsSync(), isFalse);
  });

  test('CLAUDE_CONFIG_DIR takes precedence unless it is empty', () async {
    signIn();
    limits(bothWindows);
    environment['CLAUDE_CONFIG_DIR'] = '${temp.path}/missing';
    expect((await capture())['error'], 'claude_login_missing');
    environment['CLAUDE_CONFIG_DIR'] = '';
    expect(await capture(), stored);
  });

  for (final variable in ['CLAUDE_CONFIG_DIR', 'HOME']) {
    test('claude receives a relative $variable as an absolute path', () async {
      signIn();
      limits(bothWindows);
      // More parents than the working directory has still resolve to the root.
      final relative = '${'../' * 32}${temp.path.substring(1)}';
      environment[variable] = relative;
      expect(await capture(), stored);
      expect(
        File('${temp.path}/env').readAsLinesSync(),
        contains('$variable=${Directory.current.path}/$relative'),
      );
    });
  }

  test('a login change or logout during the run stores nothing', () async {
    signIn();
    File('${temp.path}/next').writeAsStringSync(loginJson('PRIVATE-next'));
    limits(bothWindows, then: "cp '${temp.path}/next' '${login.path}'");
    await expectFailure('claude_login_changed');

    signIn();
    limits(bothWindows, then: "rm '${login.path}'");
    expect((await capture())['error'], 'claude_login_changed');
    expect(snapshots(), isEmpty);
  });

  final init = {'type': 'system', 'subtype': 'init', 'session_id': _session};
  final result = {'type': 'result'};
  List<Object?> rows(List<Object?>? value) => report({
    'rate_limits': {'limits': value},
  });
  final validReport = {
    'rate_limits': {'limits': bothWindows},
  };
  const invalid = 'claude_usage_contract_invalid';
  const malformed = 'claude_output_malformed';
  const unavailable = 'claude_usage_limits_unavailable';
  final failures = <String, (String, List<Object?>)>{
    'a missing report': (
      'claude_usage_report_missing',
      [
        init,
        {'type': 'assistant'},
        result,
      ],
    ),
    'null rate limits': (unavailable, report({'rate_limits': null})),
    'null limits': (unavailable, rows(null)),
    'empty limits': (unavailable, rows([])),
    'no known window': (
      'claude_usage_windows_missing',
      rows([row('weekly_scoped', 5)]),
    ),
    'windows without a reset': (
      'claude_usage_windows_missing',
      rows([row('session', 0), row('weekly_all', 0)]),
    ),
    'a missing session ID': (malformed, [result]),
    'a missing result': (malformed, rows([row('session', 5)]).sublist(0, 2)),
    'a non-object line': (malformed, ['PRIVATE']),
    'a report of the wrong type': (invalid, report('PRIVATE')),
    'rate limits of the wrong type': (
      invalid,
      report({'rate_limits': 'PRIVATE'}),
    ),
    'limits of the wrong type': (
      invalid,
      report({
        'rate_limits': {'limits': 'PRIVATE'},
      }),
    ),
    'two reports': (
      invalid,
      [
        ...rows([row('session', 5)]).sublist(0, 2),
        ...rows([row('session', 5)]).sublist(1),
      ],
    ),
    'a second run after a run without a report': (
      malformed,
      [init, result, ...report(validReport, session: 'PRIVATE-other')],
    ),
    'a report after the result': (
      malformed,
      [init, result, ...report(validReport).sublist(1, 2)],
    ),
    'a message after the result': (
      malformed,
      [
        ...report(validReport),
        {'type': 'future'},
      ],
    ),
    'a report before the init': (
      malformed,
      [report(validReport)[1], init, result],
    ),
    'a report after an init without a session ID': (
      malformed,
      [
        {'type': 'system', 'subtype': 'init'},
        ...report(validReport).sublist(1),
      ],
    ),
    for (final type in ['assistant', 'result', 'future'])
      'a message of type $type from another session': (
        malformed,
        [
          for (final message in [
            init,
            {'type': 'assistant', 'usage_report': validReport},
            {'type': 'future'},
            result,
          ])
            message['type'] == type
                ? {...message, 'session_id': 'PRIVATE-other'}
                : message,
        ],
      ),
    'a second init': (malformed, [init, ...report(validReport)]),
    'a second init after one without a session ID': (
      malformed,
      [
        {'type': 'system', 'subtype': 'init'},
        ...report(validReport),
      ],
    ),
    'a row of the wrong type': (invalid, rows(['PRIVATE'])),
    'a percentage above 100': (invalid, rows([row('session', 100.1)])),
    'a negative percentage': (invalid, rows([row('weekly_all', -1)])),
    'a text percentage': (invalid, rows([row('session', '5')])),
    'a null percentage': (invalid, rows([row('session', null)])),
    'an invalid reset': (invalid, rows([row('session', 5, 'PRIVATE')])),
    'a numeric reset': (invalid, rows([row('session', 5, 1798272000)])),
    'a reset without an offset': (
      invalid,
      rows([row('session', 5, '2026-12-26T08:00:00')]),
    ),
    for (final reset in [
      '2026-02-30T00:00:00Z',
      '2026-13-01T00:00:00+09:00',
      '2026-12-26T24:00:00Z',
      '2026-12-26T25:61:00Z',
      '2026-12-26T08:00:60Z',
      '2026-12-26T08:00:00+24:00',
      '2026-12-26T08:00:00+09:60',
    ])
      'the out-of-range reset $reset': (
        invalid,
        rows([row('session', 5, reset)]),
      ),
    'a duplicate session': (
      invalid,
      rows([row('session', 5), row('session', 5)]),
    ),
    'a duplicate week': (
      invalid,
      rows([row('weekly_all', 5), row('weekly_all', 6)]),
    ),
  };
  test('accepts messages that repeat the session ID of the init', () async {
    signIn();
    output([
      for (final message in report(validReport))
        {...message! as Map<String, Object?>, 'session_id': _session},
    ]);
    expect(await capture(), stored);
    expect(snapshots(), hasLength(1));
  });

  for (final MapEntry(key: name, value: (category, messages))
      in failures.entries) {
    test('records $category for $name', () async {
      signIn();
      output(messages);
      await expectFailure(category);
      expect(startCount(), 1);
    });
  }

  test('records malformed text and invalid UTF-8', () async {
    signIn();
    fake('echo PRIVATE');
    await expectFailure(malformed);
    fake(r"printf '\377\n'");
    expect((await capture())['error'], malformed);
  });

  test('records a non-zero exit even with a valid report', () async {
    signIn();
    limits(bothWindows, then: 'echo PRIVATE >&2; exit 1');
    await expectFailure('claude_failed');
  });

  test('records a missing executable', () async {
    signIn();
    await expectFailure('claude_not_found');
  });

  test('records an executable that cannot start', () async {
    signIn();
    File(executable).writeAsStringSync('PRIVATE');
    await expectFailure('claude_start_failed');
  });

  for (final (name, trap) in [
    ('terminates', ''),
    ('force-kills', "trap '' TERM"),
  ]) {
    test('$name a child that times out', () async {
      signIn();
      fake('''
$trap
echo \$\$ > '${temp.path}/pid'
while :; do sleep 0.05; done
''');
      await expectFailure(
        'claude_timed_out',
        timeout: const Duration(seconds: 1),
      );
      final pid = File('${temp.path}/pid').readAsStringSync().trim();
      expect(Process.runSync('kill', ['-0', pid]).exitCode, isNot(0));
      expect(startCount(), 1);
    });
  }

  for (final excess in [0, 1]) {
    test('limits the output size, $excess bytes above the limit', () async {
      signIn();
      limits(bothWindows);
      final file = File('${temp.path}/output');
      final padding =
          CaptureClaudeUsageCommand.outputLimitBytes +
          excess -
          file.lengthSync();
      file.writeAsStringSync(' ' * padding, mode: FileMode.append);
      if (excess == 0) {
        expect(await capture(), stored);
      } else {
        await expectFailure(malformed);
      }
    });
  }

  for (final (name, trap) in [
    ('terminates', ''),
    ('force-kills', "trap '' TERM"),
  ]) {
    test('$name a running child that exceeds the output limit', () async {
      signIn();
      // The output is finite, so that a missing limit cannot exhaust memory.
      fake('''
$trap
echo \$\$ > '${temp.path}/pid'
head -c ${2 * CaptureClaudeUsageCommand.outputLimitBytes} /dev/zero
while :; do sleep 0.05; done
''');
      await expectFailure(malformed, timeout: const Duration(seconds: 5));
      final pid = File('${temp.path}/pid').readAsStringSync().trim();
      expect(Process.runSync('kill', ['-0', pid]).exitCode, isNot(0));
      expect(startCount(), 1);
    });
  }

  test('stores the one window that a report contains', () async {
    signIn();
    limits([row('weekly_all', 5, '2026-12-30T00:00:00Z')]);
    expect(await capture(), stored);
    expect(snapshots().single['five_hour_used_percentage'], isNull);
    expect(snapshots().single['seven_day_used_percentage'], 5);
    expect(snapshots().single['seven_day_resets_at_ms'], 1798588800000);
  });

  for (final percent in [0, 5]) {
    test('a window at $percent% without a reset hides no re-issue', () async {
      signIn();
      limits([
        row('session', percent),
        row('weekly_all', 50.5, '2026-12-30T00:00:00Z'),
      ]);
      now = DateTime.utc(2026, 12, 26, 7);
      expect(await ingest(fiveHourUsed: 80), stored);
      now = DateTime.utc(2026, 12, 26, 9);
      expect(await capture(), stored);
      now = DateTime.utc(2026, 12, 26, 10);
      expect(await ingest(fiveHourUsed: 3, fiveHour: 1798297200), stored);

      final result = const InspectResetsCommand().run([
        '--json',
        '--database',
        database,
      ]);
      final resets = result.payload['resets']! as Map<String, Object?>;
      final event = (resets['claude']! as List<Map<String, Object?>>).single;
      expect(event['window'], 'fiveHour');
      expect(event['observedAt'], '2026-12-26T10:00:00.000Z');
      expect(event['previousUsedPercent'], 80);
      expect(event['usedPercent'], 3);
      expect(snapshots()[1]['five_hour_used_percentage'], isNull);
      expect(snapshots()[1]['seven_day_used_percentage'], 50.5);
    });
  }

  test('reports a session bound to another account as skipped', () async {
    signIn();
    limits(bothWindows, session: 'interactive');
    await ingest(user: 'other');
    expect(await capture(), skipped);
    expect(snapshots(), hasLength(1));
    expect(attempts().single['status'], 'skipped');
    expect(attempts().single['error_category'], isNull);
  });

  test('reports the weekly reset of another account as skipped', () async {
    signIn();
    limits(bothWindows);
    final start = now.subtract(const Duration(hours: 2));
    await ingest(weekly: 1798500000, at: start);
    for (var index = 0; index < 3; index++) {
      await ingest(
        user: 'other',
        session: 'other',
        at: start.add(Duration(minutes: 5 * index)),
      );
    }
    expect(snapshots(), hasLength(4));
    expect(await capture(), skipped);
    expect(snapshots(), hasLength(4));
    expect(attempts().single['status'], 'skipped');
  });

  test('reports an observation stored during the run as skipped', () async {
    signIn();
    limits(bothWindows, then: 'sleep 1');
    final pending = capture();
    while (startCount() == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await ingest(), stored);
    expect(await pending, skipped);
    expect(snapshots(), hasLength(1));
    expect(attempts().single['status'], 'skipped');
  });

  for (final (status, session) in [
    ('stored', _session),
    ('skipped', 'interactive'),
  ]) {
    test('a $status attempt that cannot be written stores no quota', () async {
      signIn();
      limits(bothWindows, session: session);
      await ingest(user: 'other');
      final db = sqlite3.open(database);
      db.execute('''
        CREATE TABLE claude_usage_capture_attempts (
          id INTEGER PRIMARY KEY,
          observed_at_ms INTEGER NOT NULL,
          status TEXT NOT NULL,
          error_category TEXT
        );
        CREATE TRIGGER reject BEFORE INSERT ON claude_usage_capture_attempts
        WHEN NEW.status = '$status'
        BEGIN SELECT RAISE(ABORT, 'rejected'); END;
      ''');
      db.close();

      expect(await capture(), {
        'accepted': false,
        'error': 'persistence_failed',
      });
      expect(snapshots(), hasLength(1));
      expect(select('SELECT * FROM claude_session_accounts'), hasLength(1));
      expect(attempts().single['status'], 'failed');
      expect(attempts().single['error_category'], 'persistence_failed');
    });
  }

  test('existing readers accept a database after a failed run', () async {
    signIn();
    await expectFailure('claude_not_found');
    final options = ['--json', '--database', database];
    expect(const InspectLatestCommand().run(options).exitCode, 0);
    expect(const InspectResetsCommand().run(options).exitCode, 0);
    final export = const ExportStateCommand().run([
      ...options,
      '--output',
      '${temp.path}/state.json',
    ]);
    expect(export.exitCode, 0);
  });

  test('rejects invalid arguments and an unusable database', () async {
    signIn();
    limits(bothWindows);
    final command = CaptureClaudeUsageCommand(
      executable: executable,
      environment: environment,
    );
    for (final arguments in [
      <String>[],
      ['--database', 'relative'],
      ['--database', database, '--json'],
    ]) {
      final result = await command.run(arguments);
      expect(result.exitCode, 64);
      expect(result.payload, {'accepted': false, 'error': 'invalid_input'});
    }
    final unusable = await command.run(['--database', '/dev/null']);
    expect(unusable.exitCode, 1);
    expect(unusable.payload, {
      'accepted': false,
      'error': 'persistence_failed',
    });
    expect(startCount(), 0);
  });
}
