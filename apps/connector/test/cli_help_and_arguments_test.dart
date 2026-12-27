import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const _commands = {
  'capture-antigravity': ['--database'],
  'capture-claude-usage': ['--database'],
  'capture-codex-rate-limits': ['--database'],
  'capture-provider-status': ['--database', '--json'],
  'export-state': ['--database', '--json', '--output'],
  'ingest-claude-statusline': ['--database', '--observed-at'],
  'inspect-latest': ['--database', '--json'],
  'inspect-resets': ['--database', '--json'],
  'monitor-provider-status': [
    '--database',
    '--dry-run',
    '--json',
    '--registration-file',
  ],
  'notify-capture-failures': ['--database', '--dry-run', '--json'],
  'notify-quota-reissues': ['--database', '--dry-run', '--json'],
};

void main() {
  late Directory home;

  setUp(() {
    home = Directory.systemTemp.createTempSync('quota-connector-help-');
  });

  tearDown(() => home.deleteSync(recursive: true));

  test('top-level help lists every command with stdin held open', () async {
    final result = await _runWithOpenStdin(['--help'], home);
    expect(result.exitCode, 0, reason: result.stderr);
    expect(result.stderr, isEmpty);
    for (final command in _commands.keys) {
      expect(result.stdout, contains(command));
    }
    expect(Directory('${home.path}/.local').existsSync(), isFalse);
  });

  for (final MapEntry(key: command, value: flags) in _commands.entries) {
    test('$command help avoids local state and an open stdin', () async {
      final result = await _runWithOpenStdin([command, '--help'], home);
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stderr, isEmpty);
      expect(result.stdout, contains('Usage: quota_connector $command'));
      expect(result.stdout, contains('Input:'));
      expect(result.stdout, contains('Example:'));
      expect(result.stdout, contains('quota_connector $command'));
      for (final flag in flags) {
        expect(result.stdout, contains(flag));
      }
      expect(Directory('${home.path}/.local').existsSync(), isFalse);
    });
  }

  final invalidCases = <({List<String> arguments, String hint})>[
    (arguments: ['capture-claude-usage'], hint: '--database is required'),
    (arguments: ['ingest-claude-statusline'], hint: '--database is required'),
    (
      arguments: ['ingest-claude-statusline', '--database'],
      hint: '--database requires an absolute path',
    ),
    (
      arguments: ['ingest-claude-statusline', '--database', 'private-value'],
      hint: '--database requires an absolute path',
    ),
    (
      arguments: [
        'ingest-claude-statusline',
        '--database',
        '/private-value',
        '--database',
        '/private-value',
      ],
      hint: '--database may appear only once',
    ),
    (
      arguments: ['ingest-claude-statusline', '--private-value'],
      hint: 'Unsupported option',
    ),
    (
      arguments: [
        'ingest-claude-statusline',
        '--database',
        '/private-value',
        '--observed-at',
        'private-value',
      ],
      hint: '--observed-at requires an ISO-8601 timestamp',
    ),
    (arguments: ['inspect-latest'], hint: '--json is required'),
    (
      arguments: ['inspect-resets', '--json', '--json'],
      hint: '--json may appear only once',
    ),
    (
      arguments: ['export-state', '--json', '--database', '/private-value'],
      hint: '--output is required',
    ),
    (
      arguments: [
        'monitor-provider-status',
        '--json',
        '--database',
        '/private-value',
        '--registration-file',
        '--private-value',
      ],
      hint: '--registration-file requires an absolute path',
    ),
  ];

  for (final (index, invalidCase) in invalidCases.indexed) {
    test(
      'invalid call ${index + 1} returns a safe correction promptly',
      () async {
        final result = await _runWithOpenStdin([
          for (final argument in invalidCase.arguments)
            if (argument == '/private-value')
              '${home.path}/private-value'
            else
              argument,
        ], home);
        expect(result.exitCode, 64, reason: result.stderr);
        expect(jsonDecode(result.stdout), {
          'accepted': false,
          'error': 'invalid_input',
        });
        expect(result.stderr, contains(invalidCase.hint));
        expect(result.stderr, contains('Example:'));
        expect(
          result.stderr,
          contains('quota_connector ${invalidCase.arguments.first}'),
        );
        expect(result.stdout + result.stderr, isNot(contains('private-value')));
        expect(File('${home.path}/private-value').existsSync(), isFalse);
        expect(Directory('${home.path}/.local').existsSync(), isFalse);
      },
    );
  }

  test('unknown commands do not echo the supplied name', () async {
    final result = await _runWithOpenStdin(['private-value'], home);
    expect(result.exitCode, 64, reason: result.stderr);
    expect(jsonDecode(result.stdout), {
      'accepted': false,
      'error': 'unsupported_command',
    });
    expect(result.stderr, contains('quota_connector --help'));
    expect(result.stdout + result.stderr, isNot(contains('private-value')));
  });
}

Future<({int exitCode, String stdout, String stderr})> _runWithOpenStdin(
  List<String> arguments,
  Directory home,
) async {
  final process = await Process.start(
    Platform.resolvedExecutable,
    ['--disable-dart-dev', 'bin/quota_connector.dart', ...arguments],
    workingDirectory: Directory.current.path,
    environment: {
      'DART_SUPPRESS_ANALYTICS': 'true',
      'HOME': home.path,
      'PUB_CACHE':
          Platform.environment['PUB_CACHE'] ??
          '${Platform.environment['HOME']}/.pub-cache',
    },
  );
  final stdout = process.stdout.transform(utf8.decoder).join();
  final stderr = process.stderr.transform(utf8.decoder).join();
  try {
    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 10),
    );
    return (exitCode: exitCode, stdout: await stdout, stderr: await stderr);
  } finally {
    await process.stdin.close();
    process.kill();
  }
}
