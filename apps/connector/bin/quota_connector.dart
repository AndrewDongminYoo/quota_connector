import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/antigravity.dart';
import 'package:quota_connector/src/capture_claude_usage_command.dart';
import 'package:quota_connector/src/capture_codex_rate_limits_command.dart';
import 'package:quota_connector/src/capture_provider_status_command.dart';
import 'package:quota_connector/src/export_state_command.dart';
import 'package:quota_connector/src/ingest_claude_statusline_command.dart';
import 'package:quota_connector/src/inspect_latest_command.dart';
import 'package:quota_connector/src/inspect_resets_command.dart';
import 'package:quota_connector/src/monitor_provider_status_command.dart';
import 'package:quota_connector/src/notify_capture_failures_command.dart';
import 'package:quota_connector/src/notify_quota_reissues_command.dart';

import 'cli_usage.dart';

Future<void> main(List<String> arguments) async {
  if (_wantsHelp(arguments)) {
    stdout.writeln(topLevelHelp());
    return;
  }
  final command = ConnectorCommand.find(arguments.firstOrNull ?? '');
  if (command == null) {
    stderr.writeln('Choose a command from quota_connector --help.');
    _writeResult(64, {'accepted': false, 'error': 'unsupported_command'});
    return;
  }
  final options = arguments.sublist(1);
  if (_wantsHelp(options)) {
    stdout.writeln(command.help());
    return;
  }
  final error = command.validate(options);
  if (error != null) {
    stderr
      ..writeln(error)
      ..writeln(command.exampleHelp());
    _writeResult(64, {'accepted': false, 'error': 'invalid_input'});
    return;
  }

  switch (command) {
    case ConnectorCommand.captureAntigravity:
      final result = await CaptureAntigravityCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.captureClaudeUsage:
      final result = await CaptureClaudeUsageCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.captureCodexRateLimits:
      final result = await CaptureCodexRateLimitsCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.captureProviderStatus:
      final result = await CaptureProviderStatusCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.exportState:
      final result = const ExportStateCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.ingestClaudeStatusline:
      final result = await const IngestClaudeStatuslineCommand().run(
        arguments: options,
        standardInput: await stdin.transform(utf8.decoder).join(),
      );
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.inspectLatest:
      final result = const InspectLatestCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.inspectResets:
      final result = const InspectResetsCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.monitorProviderStatus:
      final result = await MonitorProviderStatusCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.notifyCaptureFailures:
      final result = await const NotifyCaptureFailuresCommand().run(options);
      _writeResult(result.exitCode, result.payload);
    case ConnectorCommand.notifyQuotaReissues:
      final result = await const NotifyQuotaReissuesCommand().run(options);
      _writeResult(result.exitCode, result.payload);
  }
}

bool _wantsHelp(List<String> arguments) =>
    arguments.length == 1 && arguments.single == '--help';

void _writeResult(int code, Object payload) {
  stdout.writeln(jsonEncode(payload));
  exitCode = code;
}
