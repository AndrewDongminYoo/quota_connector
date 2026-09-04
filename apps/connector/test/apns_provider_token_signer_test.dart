import 'dart:convert';

import 'package:quota_connector/src/apns_credentials.dart';
import 'package:test/test.dart';

void main() {
  test('creates the required ES256 header and APNs claims', () {
    final issuedAt = DateTime.fromMillisecondsSinceEpoch(
      1770336245000,
      isUtc: true,
    );
    final credentials = ApnsCredentials(
      teamId: 'TEAM123456',
      keyId: 'KEY1234567',
      topic: 'com.example.connector',
      signingKeyPem: _testSigningKeyPem(),
    );

    final authorization = const ApnsProviderTokenSigner().sign(
      credentials,
      issuedAt,
    );

    final segments = authorization.value.split('.');
    expect(segments, hasLength(3));
    final header = _decodeSegment(segments[0]);
    final claims = _decodeSegment(segments[1]);
    expect(header, {'alg': 'ES256', 'kid': 'KEY1234567'});
    expect(claims['iss'], 'TEAM123456');
    expect(claims['iat'], 1770336245);
    expect(claims['iat'], isA<int>());
    expect(authorization.issuedAt, issuedAt);
  });

  test('sanitizes malformed credential failures', () {
    const marker = 'malformed-pem-marker-7ccf81';
    final credentials = ApnsCredentials(
      teamId: 'TEAM123456',
      keyId: 'KEY1234567',
      topic: 'com.example.connector',
      signingKeyPem:
          '-----BEGIN PRIVATE KEY-----\n'
          '$marker\n'
          '-----END PRIVATE KEY-----\n',
    );
    Object? thrown;

    try {
      const ApnsProviderTokenSigner().sign(
        credentials,
        DateTime.utc(2026, 2, 6),
      );
    } on Object catch (error) {
      thrown = error;
    }

    expect(thrown, isNotNull);
    expect('$thrown', isNot(contains(marker)));
    expect(thrown, isA<ApnsProviderTokenSigningException>());
  });
}

Map<String, Object?> _decodeSegment(String segment) {
  final normalized = base64Url.normalize(segment);
  final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
  return (decoded as Map).cast<String, Object?>();
}

String _testSigningKeyPem() {
  final privateKey = List<int>.generate(32, (index) => index + 1);
  final der = <int>[0x30, 0x25, 0x02, 0x01, 0x01, 0x04, 0x20, ...privateKey];
  return '-----BEGIN EC PRIVATE KEY-----\n'
      '${base64Encode(der)}\n'
      '-----END EC PRIVATE KEY-----\n';
}
