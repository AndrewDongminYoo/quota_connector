import 'dart:convert';

import 'package:crypto/crypto.dart';

final class QuotaWindow {
  const QuotaWindow({required this.usedPercentage, required this.resetsAt});

  final double usedPercentage;
  final DateTime? resetsAt;
}

final class ClaudeStatuslineSnapshot {
  const ClaudeStatuslineSnapshot._({
    required this.sessionKey,
    required this.observedAt,
    required this.fiveHour,
    required this.sevenDay,
  });

  factory ClaudeStatuslineSnapshot.parse(
    Map<String, Object?> event, {
    required DateTime observedAt,
    required List<int> installationSecret,
  }) {
    if (installationSecret.isEmpty) {
      throw ArgumentError.value(
        installationSecret,
        'installationSecret',
        'must not be empty',
      );
    }

    final sessionId = _requiredString(event['session_id'], 'session_id');
    final rateLimits = _optionalMap(event['rate_limits'], 'rate_limits');

    return ClaudeStatuslineSnapshot._(
      sessionKey: _sessionKey(sessionId, installationSecret),
      observedAt: observedAt.toUtc(),
      fiveHour: _parseWindow(rateLimits?['five_hour'], 'rate_limits.five_hour'),
      sevenDay: _parseWindow(rateLimits?['seven_day'], 'rate_limits.seven_day'),
    );
  }

  String get provider => 'claude';
  final String sessionKey;
  final DateTime observedAt;
  final QuotaWindow? fiveHour;
  final QuotaWindow? sevenDay;
}

String _sessionKey(String sessionId, List<int> installationSecret) {
  final hmac = Hmac(sha256, installationSecret);
  return hmac.convert(utf8.encode('claude:$sessionId')).toString();
}

QuotaWindow? _parseWindow(Object? value, String fieldName) {
  if (value == null) {
    return null;
  }

  final window = _optionalMap(value, fieldName)!;
  final usedPercentage = _percentage(
    window['used_percentage'],
    '$fieldName.used_percentage',
  );
  final resetsAt = _optionalTimestamp(
    window['resets_at'],
    '$fieldName.resets_at',
  );

  return QuotaWindow(usedPercentage: usedPercentage, resetsAt: resetsAt);
}

Map<String, Object?>? _optionalMap(Object? value, String fieldName) {
  if (value == null) {
    return null;
  }
  if (value is! Map) {
    throw FormatException('$fieldName must be an object');
  }

  return Map<String, Object?>.from(value);
}

String _requiredString(Object? value, String fieldName) {
  if (value is String && value.isNotEmpty) {
    return value;
  }
  throw FormatException('$fieldName must be a non-empty string');
}

double _percentage(Object? value, String fieldName) {
  if (value is! num || !value.isFinite) {
    throw FormatException('$fieldName must be a finite number');
  }

  final normalized = value.toDouble();
  if (normalized < 0 || normalized > 100) {
    throw FormatException('$fieldName must be between 0 and 100');
  }
  return normalized;
}

DateTime? _optionalTimestamp(Object? value, String fieldName) {
  if (value == null) {
    return null;
  }
  // The status line sends epoch seconds.
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(
      value * Duration.millisecondsPerSecond,
      isUtc: true,
    );
  }
  if (value is! String) {
    throw FormatException(
      '$fieldName must be epoch seconds or an ISO-8601 string',
    );
  }

  final parsed = DateTime.tryParse(value);
  if (parsed == null) {
    throw FormatException(
      '$fieldName must be epoch seconds or an ISO-8601 string',
    );
  }
  return parsed.toUtc();
}
