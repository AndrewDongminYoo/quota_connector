import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quota_mobile/src/push_alerts_setup_card.dart';
import 'package:quota_mobile/src/push_registration.dart';

void main() {
  testWidgets('renders the outage alert setup labels and loaded statuses', (
    tester,
  ) async {
    final client = _FakePushRegistrationClient(
      status: const PushRegistrationState(
        permission: PushPermission.authorized,
        apnsRegistration: ApnsRegistration.registered,
        iCloudRegistration: ICloudRegistration.written,
      ),
    );

    await _pump(tester, client);

    expect(find.text('Outage alerts'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('APNs registration'), findsOneWidget);
    expect(find.text('iCloud registration'), findsOneWidget);
    expect(find.text('Enable outage alerts'), findsOneWidget);
    expect(find.text('authorized'), findsOneWidget);
    expect(find.text('registered'), findsOneWidget);
    expect(find.text('written'), findsOneWidget);
  });

  testWidgets('one tap starts one enable call and refreshes each status row', (
    tester,
  ) async {
    final completed = Completer<PushRegistrationState>();
    final client = _FakePushRegistrationClient(
      status: const PushRegistrationState(
        permission: PushPermission.notDetermined,
        apnsRegistration: ApnsRegistration.notRegistered,
        iCloudRegistration: ICloudRegistration.notWritten,
      ),
      enableResult: completed.future,
    );

    await _pump(tester, client);
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pump();
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pump();

    expect(client.enableCalls, 1);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Enable outage alerts'),
          )
          .onPressed,
      isNull,
    );

    completed.complete(
      const PushRegistrationState(
        permission: PushPermission.authorized,
        apnsRegistration: ApnsRegistration.registered,
        iCloudRegistration: ICloudRegistration.failed,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('authorized'), findsOneWidget);
    expect(find.text('registered'), findsOneWidget);
    expect(find.text('failed'), findsOneWidget);
  });

  testWidgets(
    'keeps every status row readable with large text in a narrow view',
    (tester) async {
      final client = _FakePushRegistrationClient(
        status: const PushRegistrationState(
          permission: PushPermission.notDetermined,
          apnsRegistration: ApnsRegistration.notRegistered,
          iCloudRegistration: ICloudRegistration.notWritten,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 180,
                  child: PushAlertsSetupCard(client: client),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('notDetermined'), findsOneWidget);
      expect(find.text('APNs registration'), findsOneWidget);
      expect(find.text('notRegistered'), findsOneWidget);
      expect(find.text('iCloud registration'), findsOneWidget);
      expect(find.text('notWritten'), findsOneWidget);
    },
  );

  testWidgets('does not replace enabled statuses with a stale initial status', (
    tester,
  ) async {
    final initial = Completer<PushRegistrationState>();
    const enabled = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.registered,
      iCloudRegistration: ICloudRegistration.written,
    );
    final client = _FakePushRegistrationClient(
      status: const PushRegistrationState(
        permission: PushPermission.notDetermined,
        apnsRegistration: ApnsRegistration.notRegistered,
        iCloudRegistration: ICloudRegistration.notWritten,
      ),
      statusResult: initial.future,
      enableResult: Future.value(enabled),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PushAlertsSetupCard(client: client)),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pumpAndSettle();

    expect(find.text('authorized'), findsOneWidget);
    expect(find.text('registered'), findsOneWidget);
    expect(find.text('written'), findsOneWidget);

    initial.complete(client.status);
    await tester.pumpAndSettle();

    expect(find.text('authorized'), findsOneWidget);
    expect(find.text('registered'), findsOneWidget);
    expect(find.text('written'), findsOneWidget);
    expect(find.text('notDetermined'), findsNothing);
    expect(find.text('notRegistered'), findsNothing);
    expect(find.text('notWritten'), findsNothing);
  });

  testWidgets('refreshes a pending enable result to a written registration', (
    tester,
  ) async {
    const initial = PushRegistrationState(
      permission: PushPermission.notDetermined,
      apnsRegistration: ApnsRegistration.notRegistered,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const pending = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.pending,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const terminal = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.registered,
      iCloudRegistration: ICloudRegistration.written,
    );
    final terminalResult = Completer<PushRegistrationState>();
    final client = _FakePushRegistrationClient(
      status: initial,
      statusResults: [Future.value(initial), terminalResult.future],
      enableResult: Future.value(pending),
    );

    await _pump(
      tester,
      client,
      pollInterval: Duration.zero,
      maximumPollAttempts: 3,
    );
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pump();

    expect(client.getStatusCalls, 2);
    expect(find.text('pending'), findsOneWidget);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Enable outage alerts'),
          )
          .onPressed,
      isNull,
    );

    terminalResult.complete(terminal);
    await tester.pumpAndSettle();

    expect(client.getStatusCalls, 2);
    expect(find.text('authorized'), findsOneWidget);
    expect(find.text('registered'), findsOneWidget);
    expect(find.text('written'), findsOneWidget);
    expect(find.text('pending'), findsNothing);
  });

  testWidgets('stops polling when APNs registration fails', (tester) async {
    const initial = PushRegistrationState(
      permission: PushPermission.notDetermined,
      apnsRegistration: ApnsRegistration.notRegistered,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const pending = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.pending,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const failed = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.failed,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    final client = _FakePushRegistrationClient(
      status: initial,
      statusResults: [Future.value(initial), Future.value(failed)],
      enableResult: Future.value(pending),
    );

    await _pump(
      tester,
      client,
      pollInterval: Duration.zero,
      maximumPollAttempts: 3,
    );
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pumpAndSettle();

    expect(client.getStatusCalls, 2);
    expect(find.text('failed'), findsOneWidget);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Enable outage alerts'),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('stops polling after a terminal iCloud failure', (tester) async {
    const initial = PushRegistrationState(
      permission: PushPermission.notDetermined,
      apnsRegistration: ApnsRegistration.notRegistered,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const pending = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.pending,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const failed = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.registered,
      iCloudRegistration: ICloudRegistration.failed,
    );
    final client = _FakePushRegistrationClient(
      status: initial,
      statusResults: [Future.value(initial), Future.value(failed)],
      enableResult: Future.value(pending),
    );

    await _pump(
      tester,
      client,
      pollInterval: Duration.zero,
      maximumPollAttempts: 3,
    );
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pumpAndSettle();

    expect(client.getStatusCalls, 2);
    expect(find.text('registered'), findsOneWidget);
    expect(find.text('failed'), findsOneWidget);
  });

  testWidgets('keeps the latest status after the maximum poll attempts', (
    tester,
  ) async {
    const initial = PushRegistrationState(
      permission: PushPermission.notDetermined,
      apnsRegistration: ApnsRegistration.notRegistered,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    const pending = PushRegistrationState(
      permission: PushPermission.authorized,
      apnsRegistration: ApnsRegistration.pending,
      iCloudRegistration: ICloudRegistration.notWritten,
    );
    final client = _FakePushRegistrationClient(
      status: initial,
      statusResults: [
        Future.value(initial),
        Future.value(pending),
        Future.value(pending),
      ],
      enableResult: Future.value(pending),
    );

    await _pump(
      tester,
      client,
      pollInterval: Duration.zero,
      maximumPollAttempts: 2,
    );
    await tester.tap(find.text('Enable outage alerts'));
    await tester.pumpAndSettle();

    expect(client.getStatusCalls, 3);
    expect(find.text('pending'), findsOneWidget);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Enable outage alerts'),
          )
          .onPressed,
      isNotNull,
    );
  });
}

Future<void> _pump(
  WidgetTester tester,
  PushRegistrationClient client, {
  Duration pollInterval = const Duration(seconds: 1),
  int maximumPollAttempts = 10,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PushAlertsSetupCard(
          client: client,
          pollInterval: pollInterval,
          maximumPollAttempts: maximumPollAttempts,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final class _FakePushRegistrationClient implements PushRegistrationClient {
  _FakePushRegistrationClient({
    required this.status,
    this.statusResult,
    this.statusResults,
    this.enableResult,
  });

  final PushRegistrationState status;
  final Future<PushRegistrationState>? statusResult;
  final List<Future<PushRegistrationState>>? statusResults;
  final Future<PushRegistrationState>? enableResult;
  var enableCalls = 0;
  var getStatusCalls = 0;

  @override
  Future<PushRegistrationState> enable() {
    enableCalls += 1;
    return enableResult ?? Future.value(status);
  }

  @override
  Future<PushRegistrationState> getStatus() {
    final call = getStatusCalls++;
    final results = statusResults;
    if (results != null && call < results.length) {
      return results[call];
    }
    return statusResult ?? Future.value(status);
  }
}
