import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/capture_codex_rate_limits_command.dart';
import 'package:quota_connector/src/capture_provider_status_command.dart';
import 'package:quota_connector/src/export_state_command.dart';
import 'package:quota_connector/src/ingest_claude_statusline_command.dart';
import 'package:quota_connector/src/inspect_latest_command.dart';
import 'package:quota_connector/src/inspect_resets_command.dart';
import 'package:quota_connector/src/monitor_provider_status_command.dart';
import 'package:quota_connector/src/notify_quota_reissues_command.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isNotEmpty && arguments.first == 'ingest-claude-statusline') {
    final result = await const IngestClaudeStatuslineCommand().run(
      arguments: arguments.skip(1).toList(),
      standardInput: await stdin.transform(utf8.decoder).join(),
    );
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'capture-codex-rate-limits') {
    final result = await CaptureCodexRateLimitsCommand().run(
      arguments.skip(1).toList(),
    );
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'inspect-latest') {
    final result = const InspectLatestCommand().run(arguments.skip(1).toList());
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'inspect-resets') {
    final result = const InspectResetsCommand().run(arguments.skip(1).toList());
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'notify-quota-reissues') {
    final result = await const NotifyQuotaReissuesCommand().run(
      arguments.skip(1).toList(),
    );
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'export-state') {
    final result = const ExportStateCommand().run(arguments.skip(1).toList());
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'capture-provider-status') {
    final result = await CaptureProviderStatusCommand().run(
      arguments.skip(1).toList(),
    );
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  if (arguments.isNotEmpty && arguments.first == 'monitor-provider-status') {
    final result = await MonitorProviderStatusCommand().run(
      arguments.skip(1).toList(),
    );
    stdout.writeln(jsonEncode(result.payload));
    exitCode = result.exitCode;
    return;
  }

  stdout.writeln(
    jsonEncode({'accepted': false, 'error': 'unsupported_command'}),
  );
  exitCode = 64;
}
