import 'dart:async';
import 'dart:io';

/// Hands one notification to the desktop.
///
/// Delivery is a separate interface because the command has to be testable
/// without putting a banner on the operator's screen.
abstract interface class QuotaNotificationDelivery {
  /// Returns true when the notification was handed off successfully.
  Future<bool> deliver({required String title, required String body});
}

/// Delivers through `osascript`, which every macOS install already has at a
/// fixed path inside the restricted `PATH` a LaunchAgent receives.
///
/// The notification is attributed to Script Editor rather than to this
/// connector, because `osascript` carries no bundle identifier of its own.
/// Silencing Script Editor notifications therefore silences this connector.
final class OsascriptNotificationDelivery implements QuotaNotificationDelivery {
  const OsascriptNotificationDelivery({
    this.timeout = const Duration(seconds: 5),
  });

  final Duration timeout;

  @override
  Future<bool> deliver({required String title, required String body}) async {
    final Process process;
    try {
      process = await Process.start('/usr/bin/osascript', [
        '-e',
        'display notification ${_literal(body)} '
            'with title ${_literal(title)}',
      ]);
    } on Object {
      return false;
    }

    unawaited(process.stdout.drain<void>().catchError((_) {}));
    unawaited(process.stderr.drain<void>().catchError((_) {}));

    try {
      await process.stdin.close();
      return await process.exitCode.timeout(timeout) == 0;
    } on TimeoutException {
      // A scheduled job runs every five minutes, so a child that hangs would
      // stack rather than fail.
      process.kill(ProcessSignal.sigkill);
      return false;
    } on Object {
      return false;
    }
  }
}

/// Quotes a value for an AppleScript string literal.
String _literal(String value) {
  final escaped = value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  return '"$escaped"';
}
