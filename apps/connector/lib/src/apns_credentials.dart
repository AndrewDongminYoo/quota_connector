import 'package:jose/jose.dart';

final class ApnsCredentials {
  const ApnsCredentials({
    required this.teamId,
    required this.keyId,
    required this.topic,
    required this.signingKeyPem,
  });

  final String teamId;
  final String keyId;
  final String topic;
  final String signingKeyPem;

  @override
  String toString() =>
      'ApnsCredentials(teamId: $teamId, keyId: $keyId, topic: $topic)';
}

final class ApnsAuthorizationToken {
  const ApnsAuthorizationToken({
    required this.value,
    required this.issuedAt,
    this.topic = 'com.example.quotaconnector',
  });

  final String value;
  final DateTime issuedAt;
  final String topic;

  @override
  String toString() => 'ApnsAuthorizationToken(issuedAt: $issuedAt)';
}

final class ApnsProviderTokenSigningException implements Exception {
  const ApnsProviderTokenSigningException();

  @override
  String toString() => 'ApnsProviderTokenSigningException';
}

sealed class ApnsAuthorizationLoadResult {
  const ApnsAuthorizationLoadResult();
}

final class ApnsAuthorizationAvailable extends ApnsAuthorizationLoadResult {
  const ApnsAuthorizationAvailable(this.token);

  final ApnsAuthorizationToken token;
}

final class ApnsAuthorizationUnavailable extends ApnsAuthorizationLoadResult {
  const ApnsAuthorizationUnavailable(this.category);

  final String category;

  @override
  String toString() => 'ApnsAuthorizationUnavailable($category)';
}

abstract interface class ApnsCredentialSource {
  Future<ApnsAuthorizationLoadResult> load(DateTime now);
}

final class ApnsProviderTokenSigner {
  const ApnsProviderTokenSigner();

  ApnsAuthorizationToken sign(ApnsCredentials credentials, DateTime issuedAt) {
    try {
      final key = JsonWebKey.fromPem(
        credentials.signingKeyPem,
        keyId: credentials.keyId,
      );
      final builder = JsonWebSignatureBuilder()
        ..setProtectedHeader('kid', credentials.keyId)
        ..jsonContent = {
          'iss': credentials.teamId,
          'iat': issuedAt.millisecondsSinceEpoch ~/ 1000,
        };
      builder.addRecipient(key, algorithm: 'ES256');
      return ApnsAuthorizationToken(
        value: builder.build().toCompactSerialization(),
        issuedAt: issuedAt,
        topic: credentials.topic,
      );
    } on Object {
      throw const ApnsProviderTokenSigningException();
    }
  }
}
