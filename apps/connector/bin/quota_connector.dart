import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/ingest_claude_statusline_command.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty || arguments.first != 'ingest-claude-statusline') {
    stdout.writeln(
      jsonEncode({'accepted': false, 'error': 'unsupported_command'}),
    );
    exitCode = 64;
    return;
  }

  final result = await const IngestClaudeStatuslineCommand().run(
    arguments: arguments.skip(1).toList(),
    standardInput: await stdin.transform(utf8.decoder).join(),
  );
  stdout.writeln(jsonEncode(result.payload));
  exitCode = result.exitCode;
}
