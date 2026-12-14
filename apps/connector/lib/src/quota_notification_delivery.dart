import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Hands notifications to the desktop without exposing their text to the CLI.
abstract interface class QuotaNotificationDelivery {
  /// Whether the app can accept a new notification.
  Future<bool> isAvailable();

  /// Returns true when the system accepts a notification request.
  Future<bool> deliver({required String title, required String body});
}

/// Uses the QuotaBar bundle's identity to deliver native macOS notifications.
final class QuotaBarNotificationDelivery implements QuotaNotificationDelivery {
  const QuotaBarNotificationDelivery({
    this.timeout = const Duration(seconds: 5),
  });

  final Duration timeout;

  @override
  Future<bool> isAvailable() => _run('--notification-status');

  @override
  Future<bool> deliver({required String title, required String body}) => _run(
    '--deliver-notification',
    jsonEncode({'title': title, 'body': body}),
  );

  Future<bool> _run(String command, [String? payload]) async {
    final app =
        Platform.environment['QUOTA_BAR_APP'] ?? '/Applications/QuotaBar.app';
    if (app.isEmpty || File(app).absolute.path != app) {
      return false;
    }

    final Process process;
    try {
      process = await Process.start('$app/Contents/MacOS/QuotaBar', [command]);
    } on ProcessException {
      return false;
    }

    unawaited(process.stdout.drain<void>().catchError((_) {}));
    unawaited(process.stderr.drain<void>().catchError((_) {}));

    Future<int> send() async {
      if (payload != null) process.stdin.add(utf8.encode(payload));
      await process.stdin.close();
      return process.exitCode;
    }

    try {
      return await send().timeout(timeout) == 0;
    } on Object {
      process.kill(ProcessSignal.sigkill);
      return false;
    }
  }
}
