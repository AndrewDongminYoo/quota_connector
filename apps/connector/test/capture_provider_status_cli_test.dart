import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  test(
    'capture-provider-status is dispatched and validates its input',
    () async {
      final result = await Process.run(Platform.resolvedExecutable, [
        'run',
        'bin/quota_connector.dart',
        'capture-provider-status',
        '--json',
        '--database',
        'relative.sqlite',
      ], workingDirectory: Directory.current.path);

      expect(result.exitCode, 64);
      expect(jsonDecode(result.stdout as String), {
        'accepted': false,
        'error': 'invalid_input',
      });
    },
  );
}
