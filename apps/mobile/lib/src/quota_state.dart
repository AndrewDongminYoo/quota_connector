import 'dart:convert';

/// The schema version this build understands.
///
/// The document is a contract with a version, and rendering an unknown one
/// would mean guessing at quota state. A confident wrong number is worse than
/// an admitted gap, so an unrecognised version is refused instead.
const supportedSchemaVersion = 2;

/// How old a document may be before it stops describing the present.
///
/// Two capture intervals. When the Mac sleeps or the job dies, nothing is
/// written and the last document simply stays, so age is the only signal.
const stalenessThreshold = Duration(minutes: 10);

/// Raised when the document is newer, or older, than this build knows.
final class UnsupportedQuotaSchema implements Exception {
  const UnsupportedQuotaSchema({
    required this.documentVersion,
    required this.supportedVersion,
  });

  final int documentVersion;
  final int supportedVersion;

  @override
  String toString() =>
      'Document schema $documentVersion is not version $supportedVersion.';
}

/// Whether a window's reset time is a real deadline.
///
/// Decided on the Mac from the history of the window, never here: one Codex
/// bucket advances its reset time on every capture, so a countdown drawn from
/// a sliding boundary would never reach zero.
enum QuotaBoundary {
  fixed,
  sliding,
  unknown;

  static QuotaBoundary parse(Object? value) {
    return switch (value) {
      'fixed' => QuotaBoundary.fixed,
      'sliding' => QuotaBoundary.sliding,
      'unknown' => QuotaBoundary.unknown,
      _ => throw FormatException('Unknown boundary: $value'),
    };
  }
}

/// One exported document.
final class QuotaState {
  const QuotaState({
    required this.schemaVersion,
    required this.generatedAt,
    required this.providers,
  });

  final int schemaVersion;
  final DateTime generatedAt;
  final List<QuotaProvider> providers;

  /// Whether the document has stopped describing the present.
  ///
  /// The one thing computed here rather than on the Mac, because it depends on
  /// when the document is read.
  bool isStaleAt(DateTime now) {
    return now.difference(generatedAt) > stalenessThreshold;
  }

  Duration ageAt(DateTime now) => now.difference(generatedAt);

  static QuotaState parse(String contents) {
    final decoded = jsonDecode(contents);
    if (decoded is! Map) {
      throw const FormatException('The document must be an object.');
    }
    final document = Map<String, Object?>.from(decoded);

    final version = _requiredInt(document, 'schemaVersion');
    if (version != supportedSchemaVersion) {
      throw UnsupportedQuotaSchema(
        documentVersion: version,
        supportedVersion: supportedSchemaVersion,
      );
    }

    return QuotaState(
      schemaVersion: version,
      generatedAt: _requiredTimestamp(document, 'generatedAt'),
      providers: _requiredList(
        document,
        'providers',
      ).map(QuotaProvider._parse).toList(growable: false),
    );
  }
}

final class QuotaProvider {
  const QuotaProvider({
    required this.provider,
    required this.observedAt,
    required this.capture,
    required this.service,
    required this.windows,
  });

  final String provider;
  final DateTime observedAt;

  /// Null for a provider that records no capture attempts.
  ///
  /// The Claude status line writes observations directly, so its freshness is
  /// its observation time alone.
  final QuotaCapture? capture;

  /// The provider's published status, or null when no poll was recorded.
  ///
  /// The Mac reads this value from the provider's public status page.
  /// The value helps attribute a failed capture to the provider or the Mac.
  final QuotaService? service;

  final List<QuotaWindow> windows;

  bool get isAntigravity => provider == 'antigravity';

  static QuotaProvider _parse(Object? value) {
    final entry = _asMap(value, 'provider');
    final provider = _requiredString(entry, 'provider');
    final capture = entry['capture'];
    final service = entry['service'];
    final windows = _requiredList(entry, 'windows');
    return QuotaProvider(
      provider: provider,
      observedAt: _requiredTimestamp(entry, 'observedAt'),
      capture: capture == null ? null : QuotaCapture._parse(capture),
      service: service == null ? null : QuotaService._parse(service),
      windows: windows
          .where(
            (window) =>
                provider != 'antigravity' ||
                (window is Map &&
                    _geminiWindowLabels.containsKey(window['key'])),
          )
          .map(QuotaWindow._parse)
          .toList(growable: false),
    );
  }
}

/// The last capture attempt for a provider that records them.
final class QuotaCapture {
  const QuotaCapture({required this.status, required this.error});

  final String status;
  final String? error;

  /// A failing capture is not the same failure as a stale document: the Mac is
  /// awake and this provider's collection is not working.
  bool get isHealthy => status == 'complete';

  static QuotaCapture _parse(Object? value) {
    final entry = _asMap(value, 'capture');
    return QuotaCapture(
      status: _requiredString(entry, 'status'),
      error: _optionalString(entry, 'error'),
    );
  }
}

/// The provider status for the components that this connector uses.
final class QuotaService {
  const QuotaService({
    required this.observedAt,
    required this.poll,
    required this.components,
  });

  final DateTime observedAt;

  /// Whether the poll worked, in the same shape as [QuotaCapture].
  final QuotaCapture poll;

  final List<QuotaComponent> components;

  /// The status poll runs on its own schedule and can become stale alone.
  bool isStaleAt(DateTime now) =>
      now.difference(observedAt) > stalenessThreshold;

  Iterable<QuotaComponent> get troubled =>
      components.where((component) => !component.isOperational);

  static QuotaService _parse(Object? value) {
    final entry = _asMap(value, 'service');
    return QuotaService(
      observedAt: _requiredTimestamp(entry, 'observedAt'),
      poll: QuotaCapture._parse(entry['poll']),
      components: _requiredList(
        entry,
        'components',
      ).map(QuotaComponent._parse).toList(growable: false),
    );
  }
}

final class QuotaComponent {
  const QuotaComponent({required this.name, required this.status});

  final String name;

  /// The provider's own status value, shown without remapping.
  final String status;

  bool get isOperational => status == 'operational';

  static QuotaComponent _parse(Object? value) {
    final entry = _asMap(value, 'component');
    return QuotaComponent(
      name: _requiredString(entry, 'name'),
      status: _requiredString(entry, 'status'),
    );
  }
}

final class QuotaWindow {
  const QuotaWindow({
    required this.key,
    required this.usedPercent,
    required this.resetsAt,
    required this.boundary,
    required this.projection,
  });

  final String key;
  final double usedPercent;
  final DateTime? resetsAt;
  final QuotaBoundary boundary;
  final QuotaProjection projection;

  String get geminiLabel => _geminiWindowLabels[key] ?? key;

  /// Whether the reset time may be shown as a countdown.
  bool get hasDeadline => boundary == QuotaBoundary.fixed && resetsAt != null;

  static QuotaWindow _parse(Object? value) {
    final entry = _asMap(value, 'window');
    return QuotaWindow(
      key: _requiredString(entry, 'key'),
      usedPercent: _requiredNumber(entry, 'usedPercent'),
      resetsAt: _optionalTimestamp(entry, 'resetsAt'),
      boundary: QuotaBoundary.parse(entry['boundary']),
      projection: QuotaProjection._parse(entry['projection']),
    );
  }
}

const _geminiWindowLabels = {
  'gemini:fiveHour': 'Gemini five-hour',
  'gemini:sevenDay': 'Gemini weekly',
};

/// Whether the current pace runs out before the window turns over.
final class QuotaProjection {
  const QuotaProjection({
    required this.usedPercentAtReset,
    required this.exhaustedAt,
    required this.sampleCount,
  });

  final double? usedPercentAtReset;
  final DateTime? exhaustedAt;

  /// How many observations backed the projection, present even when it was
  /// withheld, so a weak reading can be shown as weak.
  final int sampleCount;

  bool get isWithheld => usedPercentAtReset == null;

  static QuotaProjection _parse(Object? value) {
    final entry = _asMap(value, 'projection');
    return QuotaProjection(
      usedPercentAtReset: _optionalNumber(entry, 'usedPercentAtReset'),
      exhaustedAt: _optionalTimestamp(entry, 'exhaustedAt'),
      sampleCount: _requiredInt(entry, 'sampleCount'),
    );
  }
}

// ------------------------------------------------------------------ parsing

Map<String, Object?> _asMap(Object? value, String field) {
  if (value is! Map) {
    throw FormatException('Field "$field" must be an object.');
  }
  return Map<String, Object?>.from(value);
}

List<Object?> _requiredList(Map<String, Object?> entry, String field) {
  final value = entry[field];
  if (value is! List) {
    throw FormatException('Field "$field" must be a list.');
  }
  return value;
}

String _requiredString(Map<String, Object?> entry, String field) {
  final value = entry[field];
  if (value is! String || value.isEmpty) {
    throw FormatException('Field "$field" must be a non-empty string.');
  }
  return value;
}

String? _optionalString(Map<String, Object?> entry, String field) {
  final value = entry[field];
  if (value == null) {
    return null;
  }
  return _requiredString(entry, field);
}

int _requiredInt(Map<String, Object?> entry, String field) {
  final value = entry[field];
  if (value is! int) {
    throw FormatException('Field "$field" must be an integer.');
  }
  return value;
}

double _requiredNumber(Map<String, Object?> entry, String field) {
  final value = entry[field];
  if (value is! num) {
    throw FormatException('Field "$field" must be a number.');
  }
  return value.toDouble();
}

double? _optionalNumber(Map<String, Object?> entry, String field) {
  final value = entry[field];
  if (value == null) {
    return null;
  }
  return _requiredNumber(entry, field);
}

DateTime _requiredTimestamp(Map<String, Object?> entry, String field) {
  final value = _requiredString(entry, field);
  final parsed = DateTime.tryParse(value);
  if (parsed == null || !parsed.isUtc) {
    throw FormatException('Field "$field" must be a UTC timestamp.');
  }
  return parsed;
}

DateTime? _optionalTimestamp(Map<String, Object?> entry, String field) {
  if (entry[field] == null) {
    return null;
  }
  return _requiredTimestamp(entry, field);
}
