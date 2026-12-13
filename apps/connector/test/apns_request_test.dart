import 'dart:convert';

import 'package:quota_connector/src/apns_credentials.dart';
import 'package:quota_connector/src/apns_request.dart';
import 'package:quota_connector/src/push_registration.dart';
import 'package:test/test.dart';

void main() {
  final attemptedAt = DateTime.utc(2026, 9, 4, 1, 2, 3);
  final authorizationToken = ApnsAuthorizationToken(
    value: 'fixture-provider-authorization',
    issuedAt: _fixtureIssuedAt,
    topic: 'com.example.custom',
  );

  for (final testCase in <({ApnsEnvironment environment, String host})>[
    (
      environment: ApnsEnvironment.development,
      host: 'api.sandbox.push.apple.com',
    ),
    (environment: ApnsEnvironment.production, host: 'api.push.apple.com'),
  ]) {
    test('selects the ${testCase.environment.name} endpoint', () {
      final request = buildApnsRequest(
        registration: PushRegistration(
          deviceToken: '0123456789abcdef',
          environment: testCase.environment,
          registeredAt: _fixtureRegisteredAt,
        ),
        authorizationToken: authorizationToken,
        body: 'Provider status changed.',
        attemptedAt: attemptedAt,
      );

      expect(request.host, testCase.host);
    });
  }

  test('builds the provider-status alert request contract', () {
    const deviceToken = '0123456789abcdef';
    final request = buildApnsRequest(
      registration: PushRegistration(
        deviceToken: deviceToken,
        environment: ApnsEnvironment.production,
        registeredAt: _fixtureRegisteredAt,
      ),
      authorizationToken: authorizationToken,
      body: 'Provider status changed.',
      attemptedAt: attemptedAt,
    );

    expect(request.path == '/3/device/$deviceToken', isTrue);
    expect(request.headers[':method'], 'POST');
    expect(request.headers[':scheme'], 'https');
    expect(request.headers[':path'] == request.path, isTrue);
    expect(
      request.headers['authorization'] == 'bearer ${authorizationToken.value}',
      isTrue,
    );
    expect(request.headers['apns-push-type'], 'alert');
    expect(request.headers['apns-topic'], 'com.example.custom');
    expect(request.headers['apns-collapse-id'], 'provider-status');
    expect(
      request.headers['apns-expiration'],
      '${attemptedAt.millisecondsSinceEpoch ~/ 1000 + 600}',
    );
    expect(request.headers['content-type'], 'application/json');
  });

  test('encodes only the alert body in the JSON payload', () {
    const alertBody = 'Provider status changed.';
    final request = buildApnsRequest(
      registration: PushRegistration(
        deviceToken: '0123456789abcdef',
        environment: ApnsEnvironment.production,
        registeredAt: _fixtureRegisteredAt,
      ),
      authorizationToken: authorizationToken,
      body: alertBody,
      attemptedAt: attemptedAt,
    );

    final payload = jsonDecode(request.body) as Map<String, dynamic>;
    final aps = payload['aps'] as Map<String, dynamic>;
    final alert = aps['alert'] as Map<String, dynamic>;
    expect(payload.keys.toSet(), {'aps'});
    expect(aps.keys.toSet(), {'alert'});
    expect(alert.keys.toSet(), {'body'});
    expect(alert['body'] == alertBody, isTrue);
  });

  test('accepts an encoded JSON payload of exactly 4096 bytes', () {
    final alertBody = '${List.filled(1355, '가').join()}aa';
    expect(_encodedPayloadLength(alertBody), 4096);

    final request = buildApnsRequest(
      registration: PushRegistration(
        deviceToken: '0123456789abcdef',
        environment: ApnsEnvironment.production,
        registeredAt: _fixtureRegisteredAt,
      ),
      authorizationToken: authorizationToken,
      body: alertBody,
      attemptedAt: attemptedAt,
    );

    expect(utf8.encode(request.body).length, 4096);
  });

  test('rejects an encoded JSON payload of 4097 bytes safely', () {
    const diagnosticMarker = 'payload-diagnostic-marker';
    final alertBody = '$diagnosticMarker${List.filled(1347, '가').join()}aa';
    expect(_encodedPayloadLength(alertBody), 4097);

    expect(
      () => buildApnsRequest(
        registration: PushRegistration(
          deviceToken: '0123456789abcdef',
          environment: ApnsEnvironment.production,
          registeredAt: _fixtureRegisteredAt,
        ),
        authorizationToken: authorizationToken,
        body: alertBody,
        attemptedAt: attemptedAt,
      ),
      throwsA(
        isA<ApnsPayloadTooLargeException>().having(
          (exception) => exception.toString().contains(diagnosticMarker),
          'contains payload text',
          isFalse,
        ),
      ),
    );
  });

  test('keeps request secrets and alert text out of diagnostics', () {
    const deviceToken = 'device-token-diagnostic-marker';
    const providerToken = 'provider-token-diagnostic-marker';
    const alertBody = 'alert-body-diagnostic-marker';
    final request = buildApnsRequest(
      registration: PushRegistration(
        deviceToken: deviceToken,
        environment: ApnsEnvironment.production,
        registeredAt: _fixtureRegisteredAt,
      ),
      authorizationToken: ApnsAuthorizationToken(
        value: providerToken,
        issuedAt: _fixtureIssuedAt,
      ),
      body: alertBody,
      attemptedAt: attemptedAt,
    );

    final diagnostic = request.toString();
    expect(diagnostic.contains(deviceToken), isFalse);
    expect(diagnostic.contains(providerToken), isFalse);
    expect(diagnostic.contains(alertBody), isFalse);
  });
}

final _fixtureIssuedAt = DateTime.utc(2026, 9, 4);
final _fixtureRegisteredAt = DateTime.utc(2026, 9, 4);

int _encodedPayloadLength(String body) => utf8
    .encode(
      jsonEncode({
        'aps': {
          'alert': {'body': body},
        },
      }),
    )
    .length;
