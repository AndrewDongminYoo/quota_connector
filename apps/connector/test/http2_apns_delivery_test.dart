import 'dart:async';
import 'dart:convert';

import 'package:quota_connector/src/apns_credentials.dart';
import 'package:quota_connector/src/apns_delivery.dart';
import 'package:quota_connector/src/apns_request.dart';
import 'package:quota_connector/src/http2_apns_delivery.dart';
import 'package:quota_connector/src/push_registration.dart';
import 'package:test/test.dart';

void main() {
  test('returns delivered when APNs accepts the request', () async {
    final transport = _FakeApnsHttp2Transport(
      response: const ApnsHttp2Response(statusCode: 200, body: []),
    );
    final ApnsDelivery delivery = Http2ApnsDelivery(transport: transport);

    final result = await delivery.send(
      registration: _registration,
      authorizationToken: _authorizationToken,
      body: 'Provider status changed.',
      attemptedAt: _attemptedAt,
    );

    expect(result, isA<ApnsDeliverySucceeded>());
    expect(transport.request, isNotNull);
    expect(transport.request!.host, 'api.sandbox.push.apple.com');
  });

  test('maps the inactive-registration rejection to a safe category', () async {
    final delivery = Http2ApnsDelivery(
      transport: _FakeApnsHttp2Transport(
        response: ApnsHttp2Response(
          statusCode: 410,
          body: utf8.encode('{"reason":"Unregistered"}'),
        ),
      ),
    );

    final result = await _send(delivery);

    expect(result, isA<ApnsDeliveryFailed>());
    expect((result as ApnsDeliveryFailed).category, 'apns_unregistered');
  });

  test('maps another APNs rejection to a fixed category', () async {
    final delivery = Http2ApnsDelivery(
      transport: _FakeApnsHttp2Transport(
        response: ApnsHttp2Response(
          statusCode: 400,
          body: utf8.encode('{"reason":"BadDeviceToken"}'),
        ),
      ),
    );

    final result = await _send(delivery);

    expect((result as ApnsDeliveryFailed).category, 'apns_rejected');
  });

  test('maps a non-APNs HTTP failure to a fixed category', () async {
    final delivery = Http2ApnsDelivery(
      transport: _FakeApnsHttp2Transport(
        response: const ApnsHttp2Response(statusCode: 503, body: []),
      ),
    );

    final result = await _send(delivery);

    expect((result as ApnsDeliveryFailed).category, 'apns_http_error');
  });

  test('maps a connection failure to a fixed category', () async {
    final delivery = Http2ApnsDelivery(
      transport: _FakeApnsHttp2Transport(
        error: const ApnsConnectionException(),
      ),
    );

    final result = await _send(delivery);

    expect((result as ApnsDeliveryFailed).category, 'apns_connection_error');
  });

  test('maps a protocol failure to a fixed category', () async {
    final delivery = Http2ApnsDelivery(
      transport: _FakeApnsHttp2Transport(error: const ApnsProtocolException()),
    );

    final result = await _send(delivery);

    expect((result as ApnsDeliveryFailed).category, 'apns_protocol_error');
  });

  test('rejects an oversized payload before calling the transport', () async {
    final transport = _FakeApnsHttp2Transport(
      response: const ApnsHttp2Response(statusCode: 200, body: []),
    );
    final delivery = Http2ApnsDelivery(transport: transport);

    final result = await delivery.send(
      registration: _registration,
      authorizationToken: _authorizationToken,
      body: List.filled(1356, '가').join(),
      attemptedAt: _attemptedAt,
    );

    expect((result as ApnsDeliveryFailed).category, 'apns_protocol_error');
    expect(transport.request, isNull);
  });

  test('maps a delivery timeout to a connection failure', () async {
    final transport = _NeverCompletingApnsHttp2Transport();
    final delivery = Http2ApnsDelivery(
      transport: transport,
      timeout: const Duration(milliseconds: 10),
    );

    final result = await _send(delivery);

    expect((result as ApnsDeliveryFailed).category, 'apns_connection_error');
    expect(transport.request, isNotNull);
  });

  test('keeps sensitive transport values out of diagnostics', () async {
    const responseMarker = 'response-diagnostic-marker';
    final response = ApnsHttp2Response(
      statusCode: 400,
      body: utf8.encode('{"reason":"$responseMarker"}'),
    );
    final delivery = Http2ApnsDelivery(
      transport: _FakeApnsHttp2Transport(response: response),
    );

    final result = await delivery.send(
      registration: _registration,
      authorizationToken: _authorizationToken,
      body: 'Provider status changed.',
      attemptedAt: _attemptedAt,
    );
    final diagnostics = <String>[
      response.toString(),
      result.toString(),
      const ApnsConnectionException().toString(),
      const ApnsProtocolException().toString(),
    ].join('\n');

    expect(diagnostics.contains(_registration.deviceToken), isFalse);
    expect(diagnostics.contains(_authorizationToken.value), isFalse);
    expect(diagnostics.contains(responseMarker), isFalse);
  });
}

Future<ApnsDeliveryResult> _send(Http2ApnsDelivery delivery) => delivery.send(
  registration: _registration,
  authorizationToken: _authorizationToken,
  body: 'Provider status changed.',
  attemptedAt: _attemptedAt,
);

final _registration = PushRegistration(
  deviceToken: '0123456789abcdef',
  environment: ApnsEnvironment.development,
  registeredAt: DateTime.utc(2026, 9, 4),
);
final _authorizationToken = ApnsAuthorizationToken(
  value: 'fixture-provider-authorization',
  issuedAt: DateTime.utc(2026, 9, 4),
);
final _attemptedAt = DateTime.utc(2026, 9, 4, 1, 2, 3);

final class _FakeApnsHttp2Transport implements ApnsHttp2Transport {
  _FakeApnsHttp2Transport({this.response, this.error});

  final ApnsHttp2Response? response;
  final Object? error;
  ApnsRequest? request;

  @override
  Future<ApnsHttp2Response> send(ApnsRequest request) async {
    this.request = request;
    final error = this.error;
    if (error != null) {
      throw error;
    }
    return response!;
  }
}

final class _NeverCompletingApnsHttp2Transport implements ApnsHttp2Transport {
  ApnsRequest? request;

  @override
  Future<ApnsHttp2Response> send(ApnsRequest request) {
    this.request = request;
    return Completer<ApnsHttp2Response>().future;
  }
}
