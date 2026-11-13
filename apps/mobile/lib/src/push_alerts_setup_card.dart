import 'package:material_ui/material_ui.dart';

import 'push_registration.dart';

class PushAlertsSetupCard extends StatefulWidget {
  const PushAlertsSetupCard({
    required this.client,
    this.pollInterval = const Duration(seconds: 1),
    this.maximumPollAttempts = 10,
    super.key,
  }) : assert(maximumPollAttempts > 0);

  final PushRegistrationClient client;
  final Duration pollInterval;
  final int maximumPollAttempts;

  @override
  State<PushAlertsSetupCard> createState() => _PushAlertsSetupCardState();
}

class _PushAlertsSetupCardState extends State<PushAlertsSetupCard> {
  PushRegistrationState _status = const PushRegistrationState.unavailable();
  var _enabling = false;
  var _requestNumber = 0;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final requestNumber = ++_requestNumber;
    final status = await _safeGetStatus();
    if (!mounted || requestNumber != _requestNumber) {
      return;
    }
    setState(() => _status = status);
  }

  Future<void> _enable() async {
    if (_enabling) {
      return;
    }
    final requestNumber = ++_requestNumber;
    setState(() => _enabling = true);
    final status = await _safeEnable();
    if (!mounted || requestNumber != _requestNumber) {
      return;
    }
    setState(() => _status = status);
    if (status.apnsRegistration == ApnsRegistration.pending) {
      await _pollForTerminalStatus(requestNumber);
    }
    if (!mounted || requestNumber != _requestNumber) {
      return;
    }
    setState(() {
      _enabling = false;
    });
  }

  Future<void> _pollForTerminalStatus(int requestNumber) async {
    for (var attempt = 0; attempt < widget.maximumPollAttempts; attempt++) {
      final status = await _safeGetStatus();
      if (!mounted || requestNumber != _requestNumber) {
        return;
      }
      setState(() => _status = status);
      if (_isTerminal(status) || attempt == widget.maximumPollAttempts - 1) {
        return;
      }
      await Future<void>.delayed(widget.pollInterval);
    }
  }

  bool _isTerminal(PushRegistrationState status) =>
      status.apnsRegistration == ApnsRegistration.failed ||
      (status.apnsRegistration == ApnsRegistration.registered &&
          (status.iCloudRegistration == ICloudRegistration.written ||
              status.iCloudRegistration == ICloudRegistration.failed));

  Future<PushRegistrationState> _safeGetStatus() async {
    try {
      return await widget.client.getStatus();
    } on Object {
      return const PushRegistrationState.unavailable();
    }
  }

  Future<PushRegistrationState> _safeEnable() async {
    try {
      return await widget.client.enable();
    } on Object {
      return const PushRegistrationState.unavailable();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Outage alerts', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            _StatusRow(label: 'Notifications', value: _status.permission.name),
            _StatusRow(
              label: 'APNs registration',
              value: _status.apnsRegistration.name,
            ),
            _StatusRow(
              label: 'iCloud registration',
              value: _status.iCloudRegistration.name,
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: _enabling ? null : _enable,
              child: const Text('Enable outage alerts'),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label)),
          const SizedBox(width: 12),
          Expanded(child: Text(value, textAlign: TextAlign.end)),
        ],
      ),
    );
  }
}
