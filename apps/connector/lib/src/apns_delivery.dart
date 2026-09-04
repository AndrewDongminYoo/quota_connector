import 'apns_credentials.dart';
import 'push_registration.dart';

abstract interface class ApnsDelivery {
  Future<ApnsDeliveryResult> send({
    required PushRegistration registration,
    required ApnsAuthorizationToken authorizationToken,
    required String body,
    required DateTime attemptedAt,
  });
}

sealed class ApnsDeliveryResult {
  const ApnsDeliveryResult();
}

final class ApnsDeliverySucceeded extends ApnsDeliveryResult {
  const ApnsDeliverySucceeded();

  @override
  String toString() => 'ApnsDeliverySucceeded';
}

final class ApnsDeliveryFailed extends ApnsDeliveryResult {
  const ApnsDeliveryFailed(this.failure);

  final ApnsDeliveryFailure failure;

  String get category => failure.category;

  @override
  String toString() => 'ApnsDeliveryFailed(category: $category)';
}

enum ApnsDeliveryFailure {
  unregistered('apns_unregistered'),
  rejected('apns_rejected'),
  httpError('apns_http_error'),
  connectionError('apns_connection_error'),
  protocolError('apns_protocol_error');

  const ApnsDeliveryFailure(this.category);

  final String category;
}
