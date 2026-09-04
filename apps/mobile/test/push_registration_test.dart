import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quota_mobile/src/push_registration.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(pushRegistrationChannelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('getStatus and enable parse every approved status value', () async {
    final payloads = [
      const {
        'permission': 'notDetermined',
        'apnsRegistration': 'notRegistered',
        'iCloudRegistration': 'notWritten',
      },
      const {
        'permission': 'denied',
        'apnsRegistration': 'pending',
        'iCloudRegistration': 'written',
      },
      const {
        'permission': 'authorized',
        'apnsRegistration': 'registered',
        'iCloudRegistration': 'failed',
      },
      const {
        'permission': 'authorized',
        'apnsRegistration': 'failed',
        'iCloudRegistration': 'failed',
      },
    ];
    var next = 0;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return payloads[next++ ~/ 2];
        });
    final client = MethodChannelPushRegistrationClient(channel: channel);

    for (final payload in payloads) {
      final expected = PushRegistrationState.fromPayload(payload);
      expect(await client.getStatus(), expected);
      expect(await client.enable(), expected);
    }

    expect(calls, [
      'getStatus',
      'enable',
      'getStatus',
      'enable',
      'getStatus',
      'enable',
      'getStatus',
      'enable',
    ]);
  });

  test('unknown and malformed payloads become unavailable', () async {
    final payloads = [
      const {
        'permission': 'authorized',
        'apnsRegistration': 'notRegistered',
        'iCloudRegistration': 'unknown',
      },
      const {
        'permission': true,
        'apnsRegistration': 'registered',
        'iCloudRegistration': 'written',
      },
      const <String, Object?>{},
      'not a map',
    ];
    var next = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => payloads[next++]);
    final client = MethodChannelPushRegistrationClient(channel: channel);

    for (var index = 0; index < payloads.length; index++) {
      expect(
        await client.getStatus(),
        const PushRegistrationState.unavailable(),
      );
    }
  });

  test(
    'platform exceptions become unavailable without native error text',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) => throw PlatformException(
              code: 'registration_failed',
              message: 'native error text must stay private',
            ),
          );
      final client = MethodChannelPushRegistrationClient(channel: channel);

      expect(await client.enable(), const PushRegistrationState.unavailable());
    },
  );
}
