import 'package:material_ui/material_ui.dart';

import 'push_alerts_setup_card.dart';
import 'push_registration.dart';
import 'quota_state.dart';
import 'quota_state_source.dart';

/// Renders the exported document, including every way it can stop being true.
///
/// The numbers are the easy half. What decides whether this screen can be
/// trusted is saying when it is out of date, because a file-reading client
/// cannot tell a quiet Mac from a broken one by looking at the numbers.
class QuotaScreen extends StatefulWidget {
  const QuotaScreen({
    required this.source,
    this.clock,
    this.pushRegistrationClient,
    super.key,
  });

  final QuotaStateSource source;
  final DateTime Function()? clock;
  final PushRegistrationClient? pushRegistrationClient;

  @override
  State<QuotaScreen> createState() => _QuotaScreenState();
}

class _QuotaScreenState extends State<QuotaScreen> {
  late Future<_Load> _load;

  @override
  void initState() {
    super.initState();
    _load = _read();
  }

  DateTime get _now => (widget.clock ?? DateTime.now)().toUtc();

  Future<_Load> _read() async {
    final String? contents;
    try {
      contents = await widget.source.read();
    } on Object {
      return const _Load.unreadable();
    }
    if (contents == null) {
      return const _Load.absent();
    }
    try {
      return _Load.loaded(QuotaState.parse(contents));
    } on UnsupportedQuotaSchema catch (error) {
      return _Load.unsupported(error);
    } on Object {
      return const _Load.unreadable();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Quota')),
      body: RefreshIndicator(
        onRefresh: () async => setState(() => _load = _read()),
        child: FutureBuilder<_Load>(
          future: _load,
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            return _body(context, snapshot.data!);
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, _Load load) {
    final state = load.state;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.pushRegistrationClient case final client?)
          PushAlertsSetupCard(client: client),
        if (load.absent)
          const _Notice(
            icon: Icons.inbox_outlined,
            title: 'Nothing exported yet',
            detail:
                'The connector has not written a document to this device. '
                'Run export-state on the Mac.',
          )
        else if (load.unreadable)
          const _Notice(
            icon: Icons.error_outline,
            title: 'The document could not be read',
            detail:
                'It is missing fields or is not the shape this app expects.',
            severe: true,
          )
        else if (load.unsupported != null)
          _Notice(
            icon: Icons.system_update_outlined,
            title: 'This app is too old for the document',
            detail:
                'The document is version ${load.unsupported!.documentVersion} '
                'and this build reads version '
                '${load.unsupported!.supportedVersion}. Nothing is shown rather '
                'than a guess.',
            severe: true,
          )
        else if (state != null) ...[
          _Freshness(state: state, now: _now),
          const SizedBox(height: 8),
          for (final provider in state.providers)
            _ProviderCard(provider: provider, now: _now),
        ],
      ],
    );
  }
}

/// How old the document is, and whether that means the Mac stopped reporting.
class _Freshness extends StatelessWidget {
  const _Freshness({required this.state, required this.now});

  final QuotaState state;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final age = _describeDuration(state.ageAt(now));
    if (!state.isStaleAt(now)) {
      return _Notice(
        icon: Icons.check_circle_outline,
        title: 'Updated $age ago',
        detail: null,
      );
    }
    return _Notice(
      icon: Icons.cloud_off_outlined,
      title: 'The Mac stopped reporting',
      detail: 'The newest document is $age old, so these numbers are behind.',
      severe: true,
    );
  }
}

class _ProviderCard extends StatelessWidget {
  const _ProviderCard({required this.provider, required this.now});

  final QuotaProvider provider;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final capture = provider.capture;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              provider.isAntigravity ? 'Antigravity' : provider.provider,
              style: theme.textTheme.titleMedium,
            ),
            if (capture != null && !capture.isHealthy) ...[
              const SizedBox(height: 6),
              Text(
                'Capture failing: ${capture.error ?? capture.status}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            if (_serviceLine(provider, now) case final line?) ...[
              const SizedBox(height: 6),
              Text(
                line,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _serviceLineIsSevere(provider, now)
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
            ],
            if (provider.isAntigravity && provider.windows.isEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Gemini quota unavailable.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            for (final window in provider.windows) ...[
              const SizedBox(height: 16),
              _WindowTile(
                window: window,
                now: now,
                showRemaining: provider.isAntigravity,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Returns the one line that the provider status contributes.
///
/// The first matching rule wins.
/// A stale poll takes priority because old component data does not describe the current state.
/// A failed capture with operational components points to the Mac.
String? _serviceLine(QuotaProvider provider, DateTime now) {
  final service = provider.service;
  if (service == null) {
    return null;
  }
  if (service.isStaleAt(now)) {
    return 'Provider status is ${_describeDuration(now.difference(service.observedAt))} old';
  }
  if (service.poll.status == 'failed') {
    return 'Provider status could not be read: ${service.poll.error}';
  }
  final troubled = service.troubled.toList();
  if (troubled.isNotEmpty) {
    final named = troubled
        .map((component) => '${component.name}: ${_spaced(component.status)}')
        .join(', ');
    return 'The provider reports $named';
  }
  final capture = provider.capture;
  if (capture != null && !capture.isHealthy) {
    return 'The provider reports no problem, so the failure is on this Mac';
  }
  return null;
}

/// Returns true when the service line reports a problem.
bool _serviceLineIsSevere(QuotaProvider provider, DateTime now) {
  final service = provider.service;
  if (service == null) {
    return false;
  }
  return service.isStaleAt(now) ||
      service.poll.status == 'failed' ||
      service.troubled.isNotEmpty;
}

/// Replaces underscores without mapping the provider's status value.
String _spaced(String status) => status.replaceAll('_', ' ');

class _WindowTile extends StatelessWidget {
  const _WindowTile({
    required this.window,
    required this.now,
    required this.showRemaining,
  });

  final QuotaWindow window;
  final DateTime now;
  final bool showRemaining;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = _displayPercent(window.usedPercent);
    final amount = '${_trimmed(percent)}%${showRemaining ? ' remaining' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                showRemaining ? window.geminiLabel : window.key,
                style: theme.textTheme.bodyLarge,
              ),
            ),
            Flexible(
              child: Text(
                amount,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (percent / 100).clamp(0, 1),
            minHeight: 6,
          ),
        ),
        const SizedBox(height: 6),
        Text(_boundaryLine(), style: theme.textTheme.bodySmall),
        Text(
          _projectionLine(),
          style: theme.textTheme.bodySmall?.copyWith(
            color: window.projection.exhaustedAt != null
                ? theme.colorScheme.error
                : null,
          ),
        ),
      ],
    );
  }

  /// A sliding boundary advances with the clock, so it gets no countdown.
  ///
  /// A deadline already in the past gets none either. The document predates
  /// its own window turning over, so counting down to it would present a past
  /// event as imminent.
  String _boundaryLine() {
    return switch (window.boundary) {
      QuotaBoundary.fixed when _isPast(window.resetsAt) =>
        'Its reset time has passed, so this window has since turned over',
      QuotaBoundary.fixed when window.resetsAt != null =>
        'Resets in ${_describeDuration(window.resetsAt!.difference(now))}',
      QuotaBoundary.fixed => 'No reset time reported',
      QuotaBoundary.sliding =>
        'Its reset time moves with the clock, so it is not a deadline',
      QuotaBoundary.unknown => 'Not enough history to know if it is a deadline',
    };
  }

  bool _isPast(DateTime? moment) => moment != null && moment.isBefore(now);

  double _displayPercent(double usedPercent) => showRemaining
      ? (100 - usedPercent).clamp(0, 100).toDouble()
      : usedPercent;

  String _projectionLine() {
    final projection = window.projection;
    final exhaustedAt = projection.exhaustedAt;
    if (_isPast(exhaustedAt)) {
      return 'It was projected to run out '
          '${_describeDuration(now.difference(exhaustedAt!))} ago';
    }
    if (exhaustedAt != null) {
      return 'Runs out in ${_describeDuration(exhaustedAt.difference(now))} '
          'at the current pace';
    }
    final atReset = projection.usedPercentAtReset;
    if (atReset != null) {
      final remaining = showRemaining ? ' remaining' : '';
      return 'About ${_trimmed(_displayPercent(atReset))}%$remaining by then '
          'at the current pace';
    }
    if (showRemaining && !window.hasDeadline) {
      return 'No projection without a fixed reset time';
    }
    if (window.boundary != QuotaBoundary.fixed) {
      return 'No projection: a moving boundary gives no deadline to run out '
          'against';
    }
    return 'Not enough history to project, from '
        '${projection.sampleCount} observations';
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.title,
    required this.detail,
    this.severe = false,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final bool severe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = severe ? theme.colorScheme.error : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(color: color),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 4),
                  Text(detail!, style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What the screen loaded, which is one of five outcomes.
final class _Load {
  const _Load._({
    this.state,
    this.absent = false,
    this.unreadable = false,
    this.unsupported,
  });

  const _Load.absent() : this._(absent: true);
  const _Load.unreadable() : this._(unreadable: true);
  const _Load.unsupported(UnsupportedQuotaSchema error)
    : this._(unsupported: error);
  const _Load.loaded(QuotaState state) : this._(state: state);

  final QuotaState? state;
  final bool absent;
  final bool unreadable;
  final UnsupportedQuotaSchema? unsupported;
}

String _trimmed(double value) {
  return value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(1);
}

/// A coarse, readable duration. Precision beyond this would imply the numbers
/// are fresher than a five-minute capture interval can make them.
///
/// A negative duration is clamped rather than rendered, so every caller must
/// decide for itself whether a moment is past before asking for a countdown:
/// clamping alone turned two hours ago into "under a minute" and presented a
/// window that had already turned over as one about to.
String _describeDuration(Duration duration) {
  final total = duration.isNegative ? Duration.zero : duration;
  if (total.inMinutes < 1) {
    return 'under a minute';
  }
  if (total.inHours < 1) {
    return '${total.inMinutes}m';
  }
  if (total.inDays < 1) {
    final minutes = total.inMinutes.remainder(60);
    return minutes == 0 ? '${total.inHours}h' : '${total.inHours}h ${minutes}m';
  }
  final hours = total.inHours.remainder(24);
  return hours == 0 ? '${total.inDays}d' : '${total.inDays}d ${hours}h';
}
