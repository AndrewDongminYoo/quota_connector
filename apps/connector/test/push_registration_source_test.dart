import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/push_registration.dart';
import 'package:quota_connector/src/push_registration_source.dart';
import 'package:test/test.dart';

const _deviceToken = '0123456789abcdef';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'push-registration-source-test-',
    );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  Future<File> writeRegistration({
    String? path,
    int schemaVersion = 1,
    String deviceToken = _deviceToken,
    String environment = 'development',
    String registeredAt = '2026-09-04T00:00:00.000Z',
  }) async {
    final file = File(
      path ?? '${temporaryDirectory.path}/push-registration.json',
    );
    await file.writeAsString(
      jsonEncode({
        'schemaVersion': schemaVersion,
        'deviceToken': deviceToken,
        'environment': environment,
        'registeredAt': registeredAt,
      }),
    );
    return file;
  }

  test('loads an approved development registration document', () async {
    final file = await writeRegistration();

    final result = const ICloudPushRegistrationSource().load(
      overridePath: file.path,
    );

    final available = result as PushRegistrationAvailable;
    expect(available.registration.deviceToken, _deviceToken);
    expect(available.registration.environment, ApnsEnvironment.development);
    expect(
      available.registration.registeredAt,
      DateTime.parse('2026-09-04T00:00:00.000Z'),
    );
    _expectSafeText(result, file.path);
  });

  test('loads the encoded iCloud Documents registration path', () async {
    final documentDirectory = Directory(
      '${temporaryDirectory.path}/Library/Mobile Documents/'
      'iCloud~com~dongminyu~quotaconnector/Documents',
    );
    await documentDirectory.create(recursive: true);
    final file = await writeRegistration(
      path: '${documentDirectory.path}/push-registration.json',
    );

    final result = ICloudPushRegistrationSource(
      homeDirectory: temporaryDirectory.path,
    ).load();

    expect(result, isA<PushRegistrationAvailable>());
    _expectSafeText(result, file.path);
  });

  test('loads an approved production registration document', () async {
    final file = await writeRegistration(environment: 'production');

    final result = const ICloudPushRegistrationSource().load(
      overridePath: file.path,
    );

    final available = result as PushRegistrationAvailable;
    expect(available.registration.environment, ApnsEnvironment.production);
    _expectSafeText(result, file.path);
  });

  test('rejects a device token that is not lowercase hexadecimal', () async {
    for (final deviceToken in [
      '0123456789abcdeF',
      '0123456789abcde',
      'not-a-token',
      '',
    ]) {
      final file = await writeRegistration(deviceToken: deviceToken);

      final result = const ICloudPushRegistrationSource().load(
        overridePath: file.path,
      );

      _expectUnavailable(result, file.path);
    }
  });

  test('rejects a registration document with an unsupported schema', () async {
    final file = await writeRegistration(schemaVersion: 2);

    final result = const ICloudPushRegistrationSource().load(
      overridePath: file.path,
    );

    _expectUnavailable(result, file.path);
  });

  test('rejects a registration timestamp that is not UTC', () async {
    final file = await writeRegistration(
      registeredAt: '2026-09-04T00:00:00.000',
    );

    final result = const ICloudPushRegistrationSource().load(
      overridePath: file.path,
    );

    _expectUnavailable(result, file.path);
  });

  test('reports a missing override document without exposing its path', () {
    final missingPath = '${temporaryDirectory.path}/missing.json';

    final result = const ICloudPushRegistrationSource().load(
      overridePath: missingPath,
    );

    _expectUnavailable(result, missingPath, category: 'registration_missing');
  });

  test(
    'uses a supplied override instead of the iCloud registration path',
    () async {
      final file = await writeRegistration();

      final result = const ICloudPushRegistrationSource().load(
        overridePath: file.path,
      );

      expect(result, isA<PushRegistrationAvailable>());
    },
  );
}

void _expectUnavailable(
  PushRegistrationLoadResult result,
  String resolvedPath, {
  String category = 'registration_invalid',
}) {
  expect(result, isA<PushRegistrationUnavailable>());
  final unavailable = result as PushRegistrationUnavailable;
  expect(unavailable.category, category);
  _expectSafeText(result, resolvedPath);
}

void _expectSafeText(PushRegistrationLoadResult result, String resolvedPath) {
  final text = '$result';
  expect(text, isNot(contains(_deviceToken)));
  expect(text, isNot(contains(resolvedPath)));
}
