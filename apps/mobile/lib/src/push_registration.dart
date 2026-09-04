import 'package:flutter/services.dart';

const pushRegistrationChannelName =
    'com.dongminyu.quotaconnector/push-registration';

enum PushPermission { unavailable, notDetermined, denied, authorized }

enum ApnsRegistration {
  unavailable,
  notRegistered,
  pending,
  registered,
  failed,
}

enum ICloudRegistration { unavailable, notWritten, written, failed }

final class PushRegistrationState {
  const PushRegistrationState({
    required this.permission,
    required this.apnsRegistration,
    required this.iCloudRegistration,
  });

  const PushRegistrationState.unavailable()
    : permission = PushPermission.unavailable,
      apnsRegistration = ApnsRegistration.unavailable,
      iCloudRegistration = ICloudRegistration.unavailable;

  final PushPermission permission;
  final ApnsRegistration apnsRegistration;
  final ICloudRegistration iCloudRegistration;

  static PushRegistrationState fromPayload(Object? payload) {
    if (payload is! Map) {
      return const PushRegistrationState.unavailable();
    }
    final permission = switch (payload['permission']) {
      'notDetermined' => PushPermission.notDetermined,
      'denied' => PushPermission.denied,
      'authorized' => PushPermission.authorized,
      _ => null,
    };
    final apnsRegistration = switch (payload['apnsRegistration']) {
      'notRegistered' => ApnsRegistration.notRegistered,
      'pending' => ApnsRegistration.pending,
      'registered' => ApnsRegistration.registered,
      'failed' => ApnsRegistration.failed,
      _ => null,
    };
    final iCloudRegistration = switch (payload['iCloudRegistration']) {
      'notWritten' => ICloudRegistration.notWritten,
      'written' => ICloudRegistration.written,
      'failed' => ICloudRegistration.failed,
      _ => null,
    };
    if (permission == null ||
        apnsRegistration == null ||
        iCloudRegistration == null) {
      return const PushRegistrationState.unavailable();
    }
    return PushRegistrationState(
      permission: permission,
      apnsRegistration: apnsRegistration,
      iCloudRegistration: iCloudRegistration,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PushRegistrationState &&
      permission == other.permission &&
      apnsRegistration == other.apnsRegistration &&
      iCloudRegistration == other.iCloudRegistration;

  @override
  int get hashCode =>
      Object.hash(permission, apnsRegistration, iCloudRegistration);
}

abstract interface class PushRegistrationClient {
  Future<PushRegistrationState> getStatus();

  Future<PushRegistrationState> enable();
}

final class MethodChannelPushRegistrationClient
    implements PushRegistrationClient {
  const MethodChannelPushRegistrationClient({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(pushRegistrationChannelName);

  final MethodChannel _channel;

  @override
  Future<PushRegistrationState> getStatus() => _invoke('getStatus');

  @override
  Future<PushRegistrationState> enable() => _invoke('enable');

  Future<PushRegistrationState> _invoke(String method) async {
    try {
      return PushRegistrationState.fromPayload(
        await _channel.invokeMethod<Object?>(method),
      );
    } on Object {
      return const PushRegistrationState.unavailable();
    }
  }
}
