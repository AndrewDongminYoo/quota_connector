import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:quota_connector/src/apns_credentials.dart';
import 'package:quota_connector/src/keychain_apns_credential_source.dart';
import 'package:test/test.dart';

const _service = 'com.example.quotaconnector.apns';
const _accounts = <String>[
  'team-id',
  'key-id',
  'topic',
  'signing-key',
  'provider-token',
  'provider-token-issued-at',
];

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1770336245000, isUtc: true);

  test('reuses a cached authorization younger than twenty minutes', () async {
    final runner = _FakeSecurityProcessRunner(
      values: _values(cachedIssuedAt: '1770335046'),
    );

    final result = await KeychainApnsCredentialSource(runner: runner).load(now);

    final available = result as ApnsAuthorizationAvailable;
    expect(available.token.topic, 'com.example.connector');
    expect(available.token.value == 'cached-authorization', isTrue);
    expect(
      available.token.issuedAt,
      DateTime.fromMillisecondsSinceEpoch(1770335046000, isUtc: true),
    );
    expect(
      runner.invocations.map((invocation) => invocation.account),
      _accounts,
    );
    expect(
      runner.invocations.every(
        (invocation) =>
            invocation.executable == '/usr/bin/security' &&
            invocation.arguments.join(' ') ==
                'find-generic-password -s $_service '
                    '-a ${invocation.account} -w' &&
            invocation.standardInput == null,
      ),
      isTrue,
    );
  });

  test('initializes absent cache entries', () async {
    for (final absentAccounts in <Set<String>>[
      {'provider-token', 'provider-token-issued-at'},
      {'provider-token'},
      {'provider-token-issued-at'},
    ]) {
      final values = _values()
        ..removeWhere((account, _) => absentAccounts.contains(account));
      final runner = _FakeSecurityProcessRunner(values: values);

      final result = await KeychainApnsCredentialSource(runner: runner)
          .load(now);

      final available = result as ApnsAuthorizationAvailable;
      expect(available.token.value == 'cached-authorization', isFalse);
      expect(available.token.issuedAt, now);
      final writes = runner.invocations
          .where((invocation) => invocation.operation == 'add-generic-password')
          .toList();
      expect(writes, hasLength(2));
      expect(writes.map((invocation) => invocation.account), [
        'provider-token',
        'provider-token-issued-at',
      ]);
      expect(writes[0].standardInput == available.token.value, isTrue);
      expect(writes[1].standardInput, '1770336245');
    }
  });

  test('decodes security hex output before signing', () async {
    final values = _values()
      ..['signing-key'] = _securityHex(_testSigningKeyPem()).toUpperCase()
      ..remove('provider-token')
      ..remove('provider-token-issued-at');
    final runner = _FakeSecurityProcessRunner(values: values);

    final result = await KeychainApnsCredentialSource(runner: runner).load(now);

    final available = result as ApnsAuthorizationAvailable;
    expect(available.token.issuedAt, now);
    expect(
      runner.invocations.where(
        (invocation) => invocation.operation == 'add-generic-password',
      ),
      hasLength(2),
    );
  });

  test('rejects malformed encoded signing keys without cache writes', () async {
    for (final signingKey in <String>['0', 'ff', 'zz']) {
      final values = _values()
        ..['signing-key'] = signingKey
        ..remove('provider-token')
        ..remove('provider-token-issued-at');
      final runner = _FakeSecurityProcessRunner(values: values);

      final result = await KeychainApnsCredentialSource(runner: runner)
          .load(now);

      final unavailable = result as ApnsAuthorizationUnavailable;
      expect(unavailable.category, 'credential_unavailable');
      expect('$unavailable', isNot(contains(signingKey)));
      expect(
        runner.invocations.any(
          (invocation) => invocation.operation == 'add-generic-password',
        ),
        isFalse,
      );
    }
  });

  test('replaces cache entries that cannot be reused', () async {
    for (final cachedIssuedAt in <String>[
      '-1',
      'not-an-integer',
      '1770336246',
      '1770335045',
      '+1770335046',
      ' 1770335046 ',
      '0x69852b46',
    ]) {
      final runner = _FakeSecurityProcessRunner(
        values: _values(cachedIssuedAt: cachedIssuedAt),
      );

      final result = await KeychainApnsCredentialSource(runner: runner)
          .load(now);

      final available = result as ApnsAuthorizationAvailable;
      expect(available.token.value == 'cached-authorization', isFalse);
      expect(available.token.issuedAt, now);
      final writes = runner.invocations
          .where((invocation) => invocation.operation == 'add-generic-password')
          .toList();
      expect(writes, hasLength(2));
      expect(writes.map((invocation) => invocation.account), [
        'provider-token',
        'provider-token-issued-at',
      ]);
      expect(
        writes.every(
          (invocation) =>
              invocation.executable == '/usr/bin/security' &&
              invocation.arguments.join(' ') ==
                  'add-generic-password -U -s $_service '
                      '-a ${invocation.account} -w' &&
              invocation.arguments.last == '-w',
        ),
        isTrue,
      );
      expect(writes[0].standardInput == available.token.value, isTrue);
      expect(writes[1].standardInput, '1770336245');
      expect(writes[0].arguments.contains(available.token.value), isFalse);
      expect(writes[0].arguments.contains(_values()['signing-key']), isFalse);
    }
  });

  test('returns safe unavailability when a credential read fails', () async {
    final runner = _FakeSecurityProcessRunner(
      values: _values(),
      failingAccount: 'key-id',
    );

    final result = await KeychainApnsCredentialSource(runner: runner).load(now);

    final unavailable = result as ApnsAuthorizationUnavailable;
    expect(unavailable.category, 'credential_unavailable');
    expect('$unavailable', isNot(contains('private-command-output')));
    expect(
      runner.invocations.any(
        (invocation) => invocation.operation == 'add-generic-password',
      ),
      isFalse,
    );
  });

  test('bounds a credential operation that never completes', () async {
    final stopwatch = Stopwatch()..start();

    final result = await KeychainApnsCredentialSource(
      runner: _NeverCompletingSecurityProcessRunner(),
      operationTimeout: const Duration(milliseconds: 10),
    ).load(now);
    stopwatch.stop();

    final unavailable = result as ApnsAuthorizationUnavailable;
    expect(unavailable.category, 'credential_unavailable');
    expect(
      '$unavailable',
      'ApnsAuthorizationUnavailable(credential_unavailable)',
    );
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('kills a timed-out local subprocess', () async {
    final temporaryDirectory = await Directory.systemTemp.createTemp(
      'security-runner-timeout-test-',
    );
    addTearDown(() => temporaryDirectory.delete(recursive: true));
    final pidFile = File('${temporaryDirectory.path}/pid');
    Object? thrown;

    try {
      await const SystemSecurityProcessRunner(
        timeout: Duration(milliseconds: 200),
      ).run('/bin/sh', [
        '-c',
        r'echo $$ > "$1"; exec /bin/sleep 30',
        'timeout-test',
        pidFile.path,
      ]);
    } on Object catch (error) {
      thrown = error;
    }

    expect(thrown, isA<SecurityProcessTimeoutException>());
    expect('$thrown', 'SecurityProcessTimeoutException');
    final processId = int.parse(await pidFile.readAsString());
    expect(Process.killPid(processId, ProcessSignal.sigterm), isFalse);
  });
}

Map<String, String> _values({String cachedIssuedAt = '1770335046'}) => {
  'team-id': 'TEAM123456',
  'key-id': 'KEY1234567',
  'topic': 'com.example.connector',
  'signing-key': _testSigningKeyPem(),
  'provider-token': 'cached-authorization',
  'provider-token-issued-at': cachedIssuedAt,
};

String _testSigningKeyPem() {
  final privateKey = List<int>.generate(32, (index) => index + 1);
  final der = <int>[0x30, 0x25, 0x02, 0x01, 0x01, 0x04, 0x20, ...privateKey];
  return '-----BEGIN EC PRIVATE KEY-----\n'
      '${base64Encode(der)}\n'
      '-----END EC PRIVATE KEY-----\n';
}

String _securityHex(String value) => utf8
    .encode(value)
    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
    .join();

final class _FakeSecurityProcessRunner implements SecurityProcessRunner {
  _FakeSecurityProcessRunner({required this.values, this.failingAccount});

  final Map<String, String> values;
  final String? failingAccount;
  final List<_Invocation> invocations = [];

  @override
  Future<SecurityProcessResult> run(
    String executable,
    List<String> arguments, {
    String? standardInput,
  }) async {
    final invocation = _Invocation(
      executable: executable,
      arguments: List.unmodifiable(arguments),
      standardInput: standardInput,
    );
    invocations.add(invocation);
    if (invocation.operation == 'find-generic-password') {
      if (invocation.account == failingAccount) {
        return const SecurityProcessResult(
          exitCode: 1,
          standardOutput: 'private-command-output',
        );
      }
      if (!values.containsKey(invocation.account)) {
        return const SecurityProcessResult(exitCode: 44, standardOutput: '');
      }
      return SecurityProcessResult(
        exitCode: 0,
        standardOutput: '${values[invocation.account]}\n',
      );
    }
    return const SecurityProcessResult(exitCode: 0, standardOutput: '');
  }
}

final class _NeverCompletingSecurityProcessRunner
    implements SecurityProcessRunner {
  @override
  Future<SecurityProcessResult> run(
    String executable,
    List<String> arguments, {
    String? standardInput,
  }) => Completer<SecurityProcessResult>().future;
}

final class _Invocation {
  const _Invocation({
    required this.executable,
    required this.arguments,
    required this.standardInput,
  });

  final String executable;
  final List<String> arguments;
  final String? standardInput;

  String get operation => arguments.first;
  String get account => arguments[arguments.indexOf('-a') + 1];
}
