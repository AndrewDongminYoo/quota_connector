import 'dart:convert';
import 'dart:io';

import 'push_registration.dart';

abstract interface class PushRegistrationSource {
  PushRegistrationLoadResult load({String? overridePath});
}

/// Reads the latest registration document from the operator's iCloud container.
final class ICloudPushRegistrationSource implements PushRegistrationSource {
  const ICloudPushRegistrationSource({String? homeDirectory})
    : _homeDirectory = homeDirectory;

  final String? _homeDirectory;

  @override
  PushRegistrationLoadResult load({String? overridePath}) {
    final registrationPath =
        overridePath ?? _productionRegistrationPath(_homeDirectory);
    if (registrationPath == null || !File(registrationPath).existsSync()) {
      return const PushRegistrationUnavailable('registration_missing');
    }

    try {
      return _parse(File(registrationPath).readAsStringSync());
    } on FileSystemException {
      return const PushRegistrationUnavailable('registration_invalid');
    } on FormatException {
      return const PushRegistrationUnavailable('registration_invalid');
    }
  }
}

final _iCloudContainerIdentifier =
    Platform.environment['QUOTA_ICLOUD_CONTAINER'] ??
    'iCloud.com.example.quotaconnector';
const _registrationFileName = 'push-registration.json';
final _lowercaseHexadecimal = RegExp(r'^[0-9a-f]+$');

String? _productionRegistrationPath(String? overrideHomeDirectory) {
  final homeDirectory = overrideHomeDirectory ?? Platform.environment['HOME'];
  if (homeDirectory == null || homeDirectory.isEmpty) {
    return null;
  }
  final encodedContainerIdentifier = _iCloudContainerIdentifier.replaceAll(
    '.',
    '~',
  );
  return '$homeDirectory/Library/Mobile Documents/'
      '$encodedContainerIdentifier/Documents/$_registrationFileName';
}

PushRegistrationLoadResult _parse(String input) {
  final Object? decoded = jsonDecode(input);
  if (decoded is! Map) {
    return const PushRegistrationUnavailable('registration_invalid');
  }

  final schemaVersion = decoded['schemaVersion'];
  final deviceToken = decoded['deviceToken'];
  final environment = decoded['environment'];
  final registeredAt = decoded['registeredAt'];
  if (schemaVersion is! int || schemaVersion != 1) {
    return const PushRegistrationUnavailable('registration_invalid');
  }
  if (deviceToken is! String ||
      deviceToken.isEmpty ||
      deviceToken.length.isOdd ||
      !_lowercaseHexadecimal.hasMatch(deviceToken)) {
    return const PushRegistrationUnavailable('registration_invalid');
  }
  final apnsEnvironment = switch (environment) {
    'development' => ApnsEnvironment.development,
    'production' => ApnsEnvironment.production,
    _ => null,
  };
  if (apnsEnvironment == null || registeredAt is! String) {
    return const PushRegistrationUnavailable('registration_invalid');
  }
  final parsedRegisteredAt = DateTime.tryParse(registeredAt);
  if (parsedRegisteredAt == null || !parsedRegisteredAt.isUtc) {
    return const PushRegistrationUnavailable('registration_invalid');
  }

  return PushRegistrationAvailable(
    PushRegistration(
      deviceToken: deviceToken,
      environment: apnsEnvironment,
      registeredAt: parsedRegisteredAt,
    ),
  );
}
