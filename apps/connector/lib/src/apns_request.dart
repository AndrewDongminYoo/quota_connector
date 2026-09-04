import 'dart:convert';

import 'apns_credentials.dart';
import 'push_registration.dart';

final class ApnsRequest {
  ApnsRequest({
    required this.host,
    required this.path,
    required Map<String, String> headers,
    required this.body,
  }) : headers = Map.unmodifiable(headers);

  final String host;
  final String path;
  final Map<String, String> headers;
  final String body;

  @override
  String toString() => 'ApnsRequest(host: $host)';
}

final class ApnsPayloadTooLargeException implements Exception {
  const ApnsPayloadTooLargeException();

  @override
  String toString() => 'ApnsPayloadTooLargeException';
}

ApnsRequest buildApnsRequest({
  required PushRegistration registration,
  required ApnsAuthorizationToken authorizationToken,
  required String body,
  required DateTime attemptedAt,
}) {
  final host = switch (registration.environment) {
    ApnsEnvironment.development => 'api.sandbox.push.apple.com',
    ApnsEnvironment.production => 'api.push.apple.com',
  };
  final path = '/3/device/${registration.deviceToken}';
  final payload = jsonEncode({
    'aps': {
      'alert': {'body': body},
    },
  });
  if (utf8.encode(payload).length > _maximumPayloadBytes) {
    throw const ApnsPayloadTooLargeException();
  }
  return ApnsRequest(
    host: host,
    path: path,
    headers: {
      ':method': 'POST',
      ':scheme': 'https',
      ':authority': host,
      ':path': path,
      'authorization': 'bearer ${authorizationToken.value}',
      'apns-push-type': 'alert',
      'apns-topic': 'com.dongminyu.quotaconnector',
      'apns-collapse-id': 'provider-status',
      'apns-expiration': '${attemptedAt.millisecondsSinceEpoch ~/ 1000 + 600}',
      'content-type': 'application/json',
    },
    body: payload,
  );
}

const _maximumPayloadBytes = 4096;
