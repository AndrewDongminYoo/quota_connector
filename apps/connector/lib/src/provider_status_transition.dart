import 'provider_status_feed_client.dart';

enum ProviderNotificationState { operational, incident }

enum ProviderStatusTransitionKind { incident, recovered }

abstract interface class ProviderStatusTransitionStore {
  ProviderStatusApplicationResult applyLatest({
    required DateTime now,
    required bool allowNotificationClaims,
  });

  void markDelivered(int attemptId);

  void markFailed(int attemptId, String category);

  void close();
}

final class ProviderStatusTransition {
  ProviderStatusTransition({
    required this.provider,
    required this.kind,
    required this.observedAt,
    required List<ProviderStatusComponent> components,
  }) : components = List.unmodifiable(components);

  final String provider;
  final ProviderStatusTransitionKind kind;
  final DateTime observedAt;
  final List<ProviderStatusComponent> components;
}

final class ProviderStatusClaim {
  ProviderStatusClaim({
    required this.attemptId,
    required List<ProviderStatusTransition> transitions,
  }) : transitions = List.unmodifiable(transitions);

  final int attemptId;
  final List<ProviderStatusTransition> transitions;
}

final class ProviderStatusApplicationResult {
  const ProviderStatusApplicationResult({
    required this.claim,
    required this.pendingTransitionCount,
  });

  final ProviderStatusClaim? claim;
  final int pendingTransitionCount;
}
