import 'account_quota_window_snapshot.dart';

enum CodexRateLimitsCaptureStatus { complete, degraded, failed }

final class CodexRateLimitsSnapshot {
  const CodexRateLimitsSnapshot._({
    required this.windows,
    required this.observedAt,
    required this.sourceVersion,
    required this.captureStatus,
    this.errorCategory,
  });

  factory CodexRateLimitsSnapshot.parse(
    Map<String, Object?> result, {
    required DateTime observedAt,
    required String sourceVersion,
  }) {
    final fallback = _requiredMap(result['rateLimits'], 'rateLimits');
    final fallbackLimitId = _optionalString(
      fallback['limitId'],
      'rateLimits.limitId',
    );
    final normalizedObservedAt = observedAt.toUtc();
    final fallbackWindows = _parseBucket(
      bucketKey: fallbackLimitId ?? '@fallback',
      bucket: fallback,
      isMapEntry: false,
      observedAt: normalizedObservedAt,
      sourceVersion: sourceVersion,
    ).toList(growable: false);
    try {
      final bucketMap = _optionalBucketMap(
        result['rateLimitsByLimitId'],
        'rateLimitsByLimitId',
      );
      if (bucketMap != null && bucketMap.isNotEmpty) {
        final windows = <AccountQuotaWindowSnapshot>[];
        for (final entry in bucketMap.entries) {
          windows.addAll(
            _parseBucket(
              bucketKey: entry.key,
              bucket: entry.value,
              isMapEntry: true,
              observedAt: normalizedObservedAt,
              sourceVersion: sourceVersion,
            ),
          );
        }
        return CodexRateLimitsSnapshot._(
          windows: List.unmodifiable(windows),
          observedAt: normalizedObservedAt,
          sourceVersion: sourceVersion,
          captureStatus: CodexRateLimitsCaptureStatus.complete,
        );
      }
    } on _MapContractMismatch {
      rethrow;
    } on FormatException {
      return CodexRateLimitsSnapshot._(
        windows: List.unmodifiable(fallbackWindows),
        observedAt: normalizedObservedAt,
        sourceVersion: sourceVersion,
        captureStatus: CodexRateLimitsCaptureStatus.degraded,
        errorCategory: 'codex_multi_bucket_contract_invalid',
      );
    }

    return CodexRateLimitsSnapshot._(
      windows: List.unmodifiable(fallbackWindows),
      observedAt: normalizedObservedAt,
      sourceVersion: sourceVersion,
      captureStatus: CodexRateLimitsCaptureStatus.complete,
    );
  }

  final List<AccountQuotaWindowSnapshot> windows;
  final DateTime observedAt;
  final String sourceVersion;
  final CodexRateLimitsCaptureStatus captureStatus;
  final String? errorCategory;
}

final class _MapContractMismatch extends FormatException {
  const _MapContractMismatch(String message) : super(message);
}

Map<String, Map<String, Object?>>? _optionalBucketMap(
  Object? value,
  String fieldName,
) {
  if (value == null) {
    return null;
  }
  if (value is! Map) {
    throw FormatException('$fieldName must be an object or null');
  }

  final buckets = <String, Map<String, Object?>>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw FormatException('$fieldName keys must be strings');
    }
    buckets[entry.key as String] = _requiredMap(
      entry.value,
      '$fieldName.${entry.key}',
    );
  }
  return buckets;
}

Iterable<AccountQuotaWindowSnapshot> _parseBucket({
  required String bucketKey,
  required Map<String, Object?> bucket,
  required bool isMapEntry,
  required DateTime observedAt,
  required String sourceVersion,
}) sync* {
  final limitId = _optionalString(bucket['limitId'], '$bucketKey.limitId');
  if (isMapEntry && limitId != null && limitId != bucketKey) {
    throw _MapContractMismatch('$bucketKey.limitId must match its map key');
  }
  final limitName = _optionalString(
    bucket['limitName'],
    '$bucketKey.limitName',
  );

  final primary = _parseWindow(
    bucket['primary'],
    '$bucketKey.primary',
    QuotaWindowSlot.primary,
  );
  if (primary != null) {
    yield _snapshot(
      bucketKey: bucketKey,
      limitId: limitId,
      limitName: limitName,
      window: primary,
      observedAt: observedAt,
      sourceVersion: sourceVersion,
    );
  }

  final secondary = _parseWindow(
    bucket['secondary'],
    '$bucketKey.secondary',
    QuotaWindowSlot.secondary,
  );
  if (secondary != null) {
    yield _snapshot(
      bucketKey: bucketKey,
      limitId: limitId,
      limitName: limitName,
      window: secondary,
      observedAt: observedAt,
      sourceVersion: sourceVersion,
    );
  }
}

AccountQuotaWindowSnapshot _snapshot({
  required String bucketKey,
  required String? limitId,
  required String? limitName,
  required _ParsedWindow window,
  required DateTime observedAt,
  required String sourceVersion,
}) {
  return AccountQuotaWindowSnapshot(
    provider: 'codex',
    bucketKey: bucketKey,
    limitId: limitId,
    limitName: limitName,
    windowSlot: window.slot,
    usedPercent: window.usedPercent,
    windowDurationMins: window.windowDurationMins,
    resetsAt: window.resetsAt,
    observedAt: observedAt,
    sourceVersion: sourceVersion,
  );
}

_ParsedWindow? _parseWindow(
  Object? value,
  String fieldName,
  QuotaWindowSlot slot,
) {
  if (value == null) {
    return null;
  }

  final window = _requiredMap(value, fieldName);
  return _ParsedWindow(
    slot: slot,
    usedPercent: _finiteIntegerNumber(
      window['usedPercent'],
      '$fieldName.usedPercent',
    ),
    windowDurationMins: _optionalPositiveInteger(
      window['windowDurationMins'],
      '$fieldName.windowDurationMins',
    ),
    resetsAt: _optionalUnixTimestamp(window['resetsAt'], '$fieldName.resetsAt'),
  );
}

Map<String, Object?> _requiredMap(Object? value, String fieldName) {
  if (value is! Map) {
    throw FormatException('$fieldName must be an object');
  }
  try {
    return Map<String, Object?>.from(value);
  } on TypeError {
    throw FormatException('$fieldName keys must be strings');
  }
}

String? _optionalString(Object? value, String fieldName) {
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw FormatException('$fieldName must be a string or null');
  }
  return value;
}

double _finiteIntegerNumber(Object? value, String fieldName) {
  if (value is! num || !value.isFinite || value != value.truncate()) {
    throw FormatException('$fieldName must be a finite integer');
  }
  return value.toDouble();
}

int? _optionalPositiveInteger(Object? value, String fieldName) {
  final integer = _optionalInteger(value, fieldName);
  if (integer != null && integer <= 0) {
    throw FormatException('$fieldName must be positive or null');
  }
  return integer;
}

int? _optionalInteger(Object? value, String fieldName) {
  if (value == null) {
    return null;
  }
  if (value is! num || !value.isFinite || value != value.truncate()) {
    throw FormatException('$fieldName must be an integer or null');
  }
  return value.toInt();
}

DateTime? _optionalUnixTimestamp(Object? value, String fieldName) {
  final seconds = _optionalInteger(value, fieldName);
  if (seconds == null) {
    return null;
  }
  try {
    return DateTime.fromMillisecondsSinceEpoch(
      seconds * Duration.millisecondsPerSecond,
      isUtc: true,
    );
  } on RangeError {
    throw FormatException('$fieldName is outside the DateTime range');
  }
}

final class _ParsedWindow {
  const _ParsedWindow({
    required this.slot,
    required this.usedPercent,
    required this.windowDurationMins,
    required this.resetsAt,
  });

  final QuotaWindowSlot slot;
  final double usedPercent;
  final int? windowDurationMins;
  final DateTime? resetsAt;
}
