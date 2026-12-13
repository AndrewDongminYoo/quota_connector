import 'dart:io';

import 'apns_credentials.dart';
import 'apns_delivery.dart';
import 'http2_apns_delivery.dart';
import 'keychain_apns_credential_source.dart';
import 'provider_status_feed_client.dart';
import 'provider_status_transition.dart';
import 'push_registration.dart';
import 'push_registration_source.dart';
import 'sqlite_provider_status_transition_store.dart';

typedef ProviderStatusTransitionStoreFactory =
    ProviderStatusTransitionStore Function(String databasePath);

final class MonitorProviderStatusCommand {
  MonitorProviderStatusCommand({
    PushRegistrationSource registrationSource =
        const ICloudPushRegistrationSource(),
    ApnsCredentialSource credentialSource =
        const KeychainApnsCredentialSource(),
    ProviderStatusTransitionStoreFactory? transitionStoreFactory,
    ApnsDelivery? delivery,
    DateTime Function()? clock,
  }) : _registrationSource = registrationSource,
       _credentialSource = credentialSource,
       _transitionStoreFactory =
           transitionStoreFactory ?? SqliteProviderStatusTransitionStore.open,
       _delivery = delivery ?? const Http2ApnsDelivery(),
       _clock = clock ?? _utcNow;

  final PushRegistrationSource _registrationSource;
  final ApnsCredentialSource _credentialSource;
  final ProviderStatusTransitionStoreFactory _transitionStoreFactory;
  final ApnsDelivery _delivery;
  final DateTime Function() _clock;

  Future<MonitorProviderStatusCommandResult> run(List<String> arguments) async {
    final _MonitorOptions options;
    try {
      options = _MonitorOptions.parse(arguments);
    } on FormatException {
      return const MonitorProviderStatusCommandResult.invalidInput();
    }

    try {
      if (options.dryRun) {
        final preview = SqliteProviderStatusTransitionStore.previewLatest(
          options.databasePath,
          now: _clock().toUtc(),
        );
        return MonitorProviderStatusCommandResult.preview(
          pending: preview.pending,
          suppressed: preview.suppressed,
        );
      }
      final store = _transitionStoreFactory(options.databasePath);
      try {
        return await _runWithStore(store, options);
      } finally {
        store.close();
      }
    } on Object {
      return const MonitorProviderStatusCommandResult.monitorFailure();
    }
  }

  Future<MonitorProviderStatusCommandResult> _runWithStore(
    ProviderStatusTransitionStore store,
    _MonitorOptions options,
  ) async {
    final attemptedAt = _clock().toUtc();
    final initial = store.applyLatest(
      now: attemptedAt,
      allowNotificationClaims: false,
    );
    if (initial.pendingTransitionCount == 0) {
      return MonitorProviderStatusCommandResult.success();
    }

    final registrationResult = _registrationSource.load(
      overridePath: options.registrationPath,
    );
    if (registrationResult case PushRegistrationUnavailable(
      category: final category,
    )) {
      return MonitorProviderStatusCommandResult.blocked(
        category: category,
        pendingTransitions: initial.pendingTransitionCount,
      );
    }
    final registration =
        (registrationResult as PushRegistrationAvailable).registration;

    final authorizationResult = await _credentialSource.load(attemptedAt);
    if (authorizationResult case ApnsAuthorizationUnavailable(
      category: final category,
    )) {
      return MonitorProviderStatusCommandResult.blocked(
        category: category,
        pendingTransitions: initial.pendingTransitionCount,
      );
    }
    final authorizationToken =
        (authorizationResult as ApnsAuthorizationAvailable).token;

    final claimed = store.applyLatest(
      now: attemptedAt,
      allowNotificationClaims: true,
    );
    final claim = claimed.claim;
    if (claim == null || claim.transitions.isEmpty) {
      return MonitorProviderStatusCommandResult.success(
        pendingTransitions: claimed.pendingTransitionCount,
      );
    }

    late final ApnsDeliveryResult deliveryResult;
    try {
      deliveryResult = await _delivery.send(
        registration: registration,
        authorizationToken: authorizationToken,
        body: renderProviderStatusAlert(claim.transitions),
        attemptedAt: attemptedAt,
      );
    } on Object {
      deliveryResult = const ApnsDeliveryFailed(
        ApnsDeliveryFailure.protocolError,
      );
    }
    final transitionCount = claim.transitions.length;
    switch (deliveryResult) {
      case ApnsDeliverySucceeded():
        store.markDelivered(claim.attemptId);
        return MonitorProviderStatusCommandResult.success(
          pendingTransitions: claimed.pendingTransitionCount,
          claimedTransitions: transitionCount,
          deliveredTransitions: transitionCount,
        );
      case ApnsDeliveryFailed(:final category):
        store.markFailed(claim.attemptId, category);
        return MonitorProviderStatusCommandResult.deliveryFailure(
          category: category,
          pendingTransitions: claimed.pendingTransitionCount,
          claimedTransitions: transitionCount,
        );
    }
  }
}

final class MonitorProviderStatusCommandResult {
  const MonitorProviderStatusCommandResult._(this.exitCode, this.payload);

  const MonitorProviderStatusCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const MonitorProviderStatusCommandResult.monitorFailure()
    : this._(1, const {'accepted': false, 'error': 'monitor_failed'});

  MonitorProviderStatusCommandResult.preview({
    required int pending,
    required int suppressed,
  }) : this._(0, {
         'accepted': true,
         'dryRun': true,
         'pendingTransitions': pending,
         'suppressedTransitions': suppressed,
       });

  MonitorProviderStatusCommandResult.success({
    int pendingTransitions = 0,
    int claimedTransitions = 0,
    int deliveredTransitions = 0,
  }) : this._(0, {
         'accepted': true,
         'pendingTransitions': pendingTransitions,
         'claimedTransitions': claimedTransitions,
         'deliveredTransitions': deliveredTransitions,
       });

  MonitorProviderStatusCommandResult.blocked({
    required String category,
    required int pendingTransitions,
  }) : this._(1, {
         'accepted': false,
         'pendingTransitions': pendingTransitions,
         'claimedTransitions': 0,
         'deliveredTransitions': 0,
         'error': category,
       });

  MonitorProviderStatusCommandResult.deliveryFailure({
    required String category,
    required int pendingTransitions,
    required int claimedTransitions,
  }) : this._(1, {
         'accepted': false,
         'pendingTransitions': pendingTransitions,
         'claimedTransitions': claimedTransitions,
         'deliveredTransitions': 0,
         'error': category,
       });

  final int exitCode;
  final Map<String, Object?> payload;
}

String renderProviderStatusAlert(List<ProviderStatusTransition> transitions) {
  final lines = <String>[];
  for (final provider in const ['codex', 'claude']) {
    for (final transition in transitions.where(
      (transition) => transition.provider == provider,
    )) {
      final label = switch (provider) {
        'codex' => 'Codex',
        'claude' => 'Claude',
        _ => throw StateError('Unsupported provider.'),
      };
      if (transition.kind == ProviderStatusTransitionKind.recovered) {
        lines.add('$label recovered.');
        continue;
      }

      final affectedComponents = <String>[];
      for (final watchedName in watchedProviderComponents[provider]!) {
        for (final component in transition.components) {
          if (component.name == watchedName &&
              component.status != 'operational') {
            affectedComponents.add(
              '${component.name} (${_renderProviderStatus(component.status)})',
            );
            break;
          }
        }
      }
      if (affectedComponents.isEmpty) {
        lines.add('$label reports a service issue.');
      } else {
        lines.add(
          '$label reports a service issue: ${affectedComponents.join(', ')}.',
        );
      }
    }
  }
  return lines.join('\n');
}

const _maximumProviderStatusLength = 32;
final _safeProviderStatus = RegExp(r'^[a-z]+(?:_[a-z]+)*$');

String _renderProviderStatus(String status) {
  if (status.length > _maximumProviderStatusLength ||
      !_safeProviderStatus.hasMatch(status)) {
    return 'issue';
  }
  return status.replaceAll('_', ' ');
}

DateTime _utcNow() => DateTime.now().toUtc();

final class _MonitorOptions {
  const _MonitorOptions({
    required this.databasePath,
    required this.dryRun,
    required this.registrationPath,
  });

  final String databasePath;
  final bool dryRun;
  final String? registrationPath;

  factory _MonitorOptions.parse(List<String> arguments) {
    String? databasePath;
    String? registrationPath;
    var dryRun = false;
    var registrationPathSeen = false;
    var jsonRequested = false;

    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (argument == '--dry-run') {
        if (dryRun) {
          throw const FormatException('The dry-run flag may appear once.');
        }
        dryRun = true;
        continue;
      }
      if (argument == '--json') {
        if (jsonRequested) {
          throw const FormatException('The JSON flag may appear once.');
        }
        jsonRequested = true;
        continue;
      }
      if (argument == '--database') {
        if (databasePath != null || index + 1 >= arguments.length) {
          throw const FormatException('A single database path is allowed.');
        }
        databasePath = arguments[++index];
        continue;
      }
      if (argument == '--registration-file') {
        if (registrationPathSeen || index + 1 >= arguments.length) {
          throw const FormatException('A single registration path is allowed.');
        }
        registrationPathSeen = true;
        registrationPath = arguments[++index];
        continue;
      }
      throw const FormatException('Unknown monitor argument.');
    }

    if (!jsonRequested) {
      throw const FormatException('The JSON output flag is required.');
    }
    if (databasePath == null || databasePath.isEmpty) {
      throw const FormatException('The database path is required.');
    }
    if (!_isAbsolute(databasePath)) {
      throw const FormatException('The database path must be absolute.');
    }
    if (registrationPathSeen &&
        (registrationPath == null ||
            registrationPath.isEmpty ||
            !_isAbsolute(registrationPath))) {
      throw const FormatException('The registration path must be absolute.');
    }
    return _MonitorOptions(
      databasePath: databasePath,
      dryRun: dryRun,
      registrationPath: registrationPath,
    );
  }
}

bool _isAbsolute(String path) => File(path).absolute.path == path;
