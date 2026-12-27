import 'dart:io';

const _sampleDirectory = r'sample_dir="$(mktemp -d)"';
const _sampleDatabase = r'--database "$sample_dir/quota.sqlite3"';
const _sampleIngest =
    r'''printf '%s\n' '{"session_id":"fixture-session","rate_limits":{"five_hour":{"used_percentage":25,"resets_at":1893456000},"seven_day":{"used_percentage":50,"resets_at":1893456000}}}' |'''
    '\n  quota_connector ingest-claude-statusline $_sampleDatabase';

enum ConnectorCommand {
  captureAntigravity(
    'capture-antigravity',
    'Capture Gemini quota through Antigravity CLI.',
    'Requires a signed-in agy on PATH. Does not read stdin.',
    requiredFlags: [CliFlag.database],
    example: 'quota_connector capture-antigravity $_sampleDatabase',
  ),
  captureClaudeUsage(
    'capture-claude-usage',
    'Capture Claude quota when no session has reported it.',
    'Requires a signed-in claude on PATH. Does not read stdin.',
    requiredFlags: [CliFlag.database],
    example: 'quota_connector capture-claude-usage $_sampleDatabase',
  ),
  captureCodexRateLimits(
    'capture-codex-rate-limits',
    'Capture quota from the local Codex App Server.',
    'Requires a signed-in codex on PATH. Does not read stdin.',
    requiredFlags: [CliFlag.database],
    example: 'quota_connector capture-codex-rate-limits $_sampleDatabase',
  ),
  captureProviderStatus(
    'capture-provider-status',
    'Poll the public Claude and OpenAI provider status feeds.',
    'Requires network access. Does not read stdin or require credentials.',
    requiredFlags: [CliFlag.database, CliFlag.json],
    example: 'quota_connector capture-provider-status --json $_sampleDatabase',
  ),
  exportState(
    'export-state',
    'Write the local quota summary for a client.',
    'Requires a readable quota database. Does not read stdin.',
    requiredFlags: [CliFlag.database, CliFlag.json, CliFlag.output],
    example:
        'quota_connector export-state --json $_sampleDatabase '
        r'--output "$sample_dir/quota-state.json"',
    seedDatabase: true,
  ),
  ingestClaudeStatusline(
    'ingest-claude-statusline',
    'Store one normalized Claude status-line observation.',
    'Reads one Claude status-line JSON object from stdin through EOF.',
    requiredFlags: [CliFlag.database],
    optionalFlags: [CliFlag.observedAt],
    example: _sampleIngest,
  ),
  inspectLatest(
    'inspect-latest',
    'Read the latest stored quota observations.',
    'Requires a readable quota database. Does not read stdin.',
    requiredFlags: [CliFlag.json],
    optionalFlags: [CliFlag.database],
    example: 'quota_connector inspect-latest --json $_sampleDatabase',
    seedDatabase: true,
  ),
  inspectResets(
    'inspect-resets',
    'Read detected quota window re-issues.',
    'Requires a readable quota database. Does not read stdin.',
    requiredFlags: [CliFlag.json],
    optionalFlags: [CliFlag.database],
    example: 'quota_connector inspect-resets --json $_sampleDatabase',
    seedDatabase: true,
  ),
  monitorProviderStatus(
    'monitor-provider-status',
    'Process or preview provider status alerts.',
    'Reads captured status from the database. Sending eligible alerts requires '
        'an Apple push registration and credentials. Does not read stdin.',
    requiredFlags: [CliFlag.database, CliFlag.json],
    optionalFlags: [CliFlag.dryRun, CliFlag.registrationFile],
    example:
        'quota_connector monitor-provider-status --json --dry-run $_sampleDatabase',
    seedDatabase: true,
  ),
  notifyCaptureFailures(
    'notify-capture-failures',
    'Announce or preview a long run of failed Codex captures.',
    'Requires a readable quota database. Sends macOS notifications through '
        'QuotaBar. Set QUOTA_BAR_APP for a custom app location. Does not read stdin.',
    requiredFlags: [CliFlag.json],
    optionalFlags: [CliFlag.database, CliFlag.dryRun],
    example:
        'quota_connector notify-capture-failures --json --dry-run $_sampleDatabase',
    seedDatabase: true,
  ),
  notifyQuotaReissues(
    'notify-quota-reissues',
    'Announce or preview newly detected quota window re-issues.',
    'Requires a readable quota database. Sends macOS notifications through '
        'QuotaBar. Set QUOTA_BAR_APP for a custom app location. Does not read stdin.',
    requiredFlags: [CliFlag.json],
    optionalFlags: [CliFlag.database, CliFlag.dryRun],
    example:
        'quota_connector notify-quota-reissues --json --dry-run $_sampleDatabase',
    seedDatabase: true,
  );

  const ConnectorCommand(
    this.commandName,
    this.summary,
    this.input, {
    required this.requiredFlags,
    this.optionalFlags = const [],
    required this.example,
    this.seedDatabase = false,
  });

  final String commandName;
  final String summary;
  final String input;
  final List<CliFlag> requiredFlags;
  final List<CliFlag> optionalFlags;
  final String example;
  final bool seedDatabase;

  static ConnectorCommand? find(String name) =>
      values.where((command) => command.commandName == name).firstOrNull;

  String exampleHelp() => [
    'Example:',
    '  $_sampleDirectory',
    if (seedDatabase) '  $_sampleIngest',
    '  $example',
  ].join('\n');

  String help() {
    final usage = [
      'Usage: quota_connector $commandName',
      for (final flag in requiredFlags) flag.syntax,
      for (final flag in optionalFlags) '[${flag.syntax}]',
    ].join(' ');
    return [
      usage,
      '',
      summary,
      'Input: $input',
      '',
      'Options:',
      for (final flag in requiredFlags)
        '  ${flag.syntax}  Required. ${flag.description}',
      for (final flag in optionalFlags)
        '  ${flag.syntax}  Optional. ${flag.description}'
            '${flag.defaultNote}',
      '  --help  Show this help.',
      '',
      exampleHelp(),
    ].join('\n');
  }

  String? validate(List<String> arguments) {
    final allowed = {
      for (final flag in [...requiredFlags, ...optionalFlags])
        flag.option: flag,
    };
    final seen = <CliFlag>{};
    for (var index = 0; index < arguments.length; index++) {
      final flag = allowed[arguments[index]];
      if (flag == null) return 'Unsupported option. See $commandName --help.';
      if (!seen.add(flag)) return '${flag.option} may appear only once.';
      if (flag.valueLabel == null) continue;
      final value = ++index < arguments.length ? arguments[index] : '';
      if (flag == CliFlag.observedAt) {
        if (DateTime.tryParse(value) == null) {
          return '${flag.option} requires an ISO-8601 timestamp.';
        }
      } else if (value.isEmpty || File(value).absolute.path != value) {
        return '${flag.option} requires an absolute path.';
      }
    }
    for (final flag in requiredFlags) {
      if (!seen.contains(flag)) return '${flag.option} is required.';
    }
    if (optionalFlags.contains(CliFlag.database) &&
        !seen.contains(CliFlag.database)) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty || File(home).absolute.path != home) {
        return '--database is required when HOME is unavailable or relative.';
      }
    }
    return null;
  }
}

enum CliFlag {
  database(
    '--database',
    'SQLite database.',
    '<absolute-path>',
    r' Defaults to $HOME/.local/state/quota_connector/quota.sqlite3.',
  ),
  dryRun(
    '--dry-run',
    'Preview pending work without writing or sending.',
    null,
    ' The default processes pending work.',
  ),
  json('--json', 'Write the result as JSON.'),
  observedAt(
    '--observed-at',
    'Observation time in ISO-8601.',
    '<timestamp>',
    ' Defaults to the current time.',
  ),
  output('--output', 'Destination for the state document.', '<absolute-path>'),
  registrationFile(
    '--registration-file',
    'Read the Apple push registration from this file.',
    '<absolute-path>',
    ' Defaults to the configured iCloud container.',
  );

  const CliFlag(
    this.option,
    this.description, [
    this.valueLabel,
    this.defaultNote = '',
  ]);

  final String option;
  final String description;
  final String? valueLabel;
  final String defaultNote;

  String get syntax => valueLabel == null ? option : '$option $valueLabel';
}

String topLevelHelp() => [
  'Usage: quota_connector <command> [options]',
  '',
  'Commands:',
  for (final command in ConnectorCommand.values)
    '  ${command.commandName.padRight(25)} ${command.summary}',
  '',
  'Run quota_connector <command> --help for options and an example.',
].join('\n');
