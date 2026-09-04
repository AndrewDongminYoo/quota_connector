enum ApnsEnvironment { development, production }

final class PushRegistration {
  const PushRegistration({
    required this.deviceToken,
    required this.environment,
    required this.registeredAt,
  });

  final String deviceToken;
  final ApnsEnvironment environment;
  final DateTime registeredAt;
}

sealed class PushRegistrationLoadResult {
  const PushRegistrationLoadResult();
}

final class PushRegistrationAvailable extends PushRegistrationLoadResult {
  const PushRegistrationAvailable(this.registration);

  final PushRegistration registration;
}

final class PushRegistrationUnavailable extends PushRegistrationLoadResult {
  const PushRegistrationUnavailable(this.category);

  final String category;
}
