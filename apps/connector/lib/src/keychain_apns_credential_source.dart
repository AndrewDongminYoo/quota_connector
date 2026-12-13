import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'apns_credentials.dart';

abstract interface class SecurityProcessRunner {
  Future<SecurityProcessResult> run(
    String executable,
    List<String> arguments, {
    String? standardInput,
  });
}

final class SecurityProcessResult {
  const SecurityProcessResult({
    required this.exitCode,
    required this.standardOutput,
  });

  final int exitCode;
  final String standardOutput;

  @override
  String toString() => 'SecurityProcessResult(exitCode: $exitCode)';
}

final class SecurityProcessTimeoutException implements Exception {
  const SecurityProcessTimeoutException();

  @override
  String toString() => 'SecurityProcessTimeoutException';
}

final class SystemSecurityProcessRunner implements SecurityProcessRunner {
  const SystemSecurityProcessRunner({
    this.timeout = const Duration(seconds: 10),
  });

  final Duration timeout;

  @override
  Future<SecurityProcessResult> run(
    String executable,
    List<String> arguments, {
    String? standardInput,
  }) async {
    final process = await Process.start(executable, arguments);
    try {
      return await _completeProcess(
        process,
        standardInput: standardInput,
      ).timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode.timeout(
        _processTerminationTimeout,
        onTimeout: () => -1,
      );
      throw const SecurityProcessTimeoutException();
    }
  }

  Future<SecurityProcessResult> _completeProcess(
    Process process, {
    required String? standardInput,
  }) async {
    final standardOutput = utf8.decoder.bind(process.stdout).join();
    final standardError = utf8.decoder.bind(process.stderr).join();
    if (standardInput != null) {
      process.stdin.writeln(standardInput);
    }
    await process.stdin.close();
    final exitCode = await process.exitCode;
    final output = await standardOutput;
    await standardError;
    return SecurityProcessResult(exitCode: exitCode, standardOutput: output);
  }
}

final class KeychainApnsCredentialSource implements ApnsCredentialSource {
  const KeychainApnsCredentialSource({
    SecurityProcessRunner runner = const SystemSecurityProcessRunner(),
    ApnsProviderTokenSigner signer = const ApnsProviderTokenSigner(),
    Duration operationTimeout = const Duration(seconds: 15),
  }) : _runner = runner,
       _signer = signer,
       _operationTimeout = operationTimeout;

  final SecurityProcessRunner _runner;
  final ApnsProviderTokenSigner _signer;
  final Duration _operationTimeout;

  @override
  Future<ApnsAuthorizationLoadResult> load(DateTime now) async {
    try {
      final credentials = ApnsCredentials(
        teamId: await _read('team-id'),
        keyId: await _read('key-id'),
        topic: await _read('topic'),
        signingKeyPem: await _readSigningKey(),
      );
      final cachedValue = await _readOptional('provider-token');
      final cachedIssuedAtText = await _readOptional(
        'provider-token-issued-at',
      );
      final nowSeconds = now.millisecondsSinceEpoch ~/ 1000;
      final cachedIssuedAtSeconds =
          cachedIssuedAtText != null &&
              _asciiDecimal.hasMatch(cachedIssuedAtText)
          ? int.tryParse(cachedIssuedAtText)
          : null;
      if (cachedValue != null &&
          cachedIssuedAtSeconds != null &&
          cachedIssuedAtSeconds >= 0 &&
          cachedIssuedAtSeconds <= nowSeconds &&
          nowSeconds - cachedIssuedAtSeconds < _providerTokenLifetimeSeconds) {
        return ApnsAuthorizationAvailable(
          ApnsAuthorizationToken(
            value: cachedValue,
            topic: credentials.topic,
            issuedAt: DateTime.fromMillisecondsSinceEpoch(
              cachedIssuedAtSeconds * 1000,
              isUtc: true,
            ),
          ),
        );
      }

      final issuedAt = DateTime.fromMillisecondsSinceEpoch(
        nowSeconds * 1000,
        isUtc: true,
      );
      final token = _signer.sign(credentials, issuedAt);
      await _write('provider-token', token.value);
      await _write('provider-token-issued-at', '$nowSeconds');
      return ApnsAuthorizationAvailable(token);
    } on Object {
      return const ApnsAuthorizationUnavailable('credential_unavailable');
    }
  }

  Future<String> _read(String account) async {
    final result = await _run('/usr/bin/security', [
      'find-generic-password',
      '-s',
      _service,
      '-a',
      account,
      '-w',
    ]);
    final value = _removeTransportLineEnding(result.standardOutput);
    if (result.exitCode != 0 || value.isEmpty) {
      throw const _CredentialUnavailable();
    }
    return value;
  }

  Future<String?> _readOptional(String account) async {
    final result = await _run('/usr/bin/security', [
      'find-generic-password',
      '-s',
      _service,
      '-a',
      account,
      '-w',
    ]);
    if (result.exitCode == _missingItemExitCode) {
      return null;
    }
    if (result.exitCode != 0) {
      throw const _CredentialUnavailable();
    }
    final value = _removeTransportLineEnding(result.standardOutput);
    return value.isEmpty ? null : value;
  }

  Future<String> _readSigningKey() async {
    final value = await _read('signing-key');
    if (!_asciiHex.hasMatch(value)) {
      return value;
    }
    if (value.length.isOdd) {
      throw const _CredentialUnavailable();
    }
    final bytes = <int>[];
    for (var offset = 0; offset < value.length; offset += 2) {
      bytes.add(int.parse(value.substring(offset, offset + 2), radix: 16));
    }
    return utf8.decode(bytes);
  }

  Future<void> _write(String account, String value) async {
    final result = await _run('/usr/bin/security', [
      'add-generic-password',
      '-U',
      '-s',
      _service,
      '-a',
      account,
      '-w',
    ], standardInput: value);
    if (result.exitCode != 0) {
      throw const _CredentialUnavailable();
    }
  }

  Future<SecurityProcessResult> _run(
    String executable,
    List<String> arguments, {
    String? standardInput,
  }) {
    return _runner
        .run(executable, arguments, standardInput: standardInput)
        .timeout(
          _operationTimeout,
          onTimeout: () => throw const _CredentialUnavailable(),
        );
  }
}

final _service =
    Platform.environment['QUOTA_APNS_SERVICE'] ??
    'com.example.quotaconnector.apns';
const _providerTokenLifetimeSeconds = 20 * 60;
const _missingItemExitCode = 44;
const _processTerminationTimeout = Duration(seconds: 1);
final _asciiDecimal = RegExp(r'^[0-9]+$');
final _asciiHex = RegExp(r'^[0-9a-fA-F]+$');

String _removeTransportLineEnding(String output) {
  if (output.endsWith('\r\n')) {
    return output.substring(0, output.length - 2);
  }
  if (output.endsWith('\n')) {
    return output.substring(0, output.length - 1);
  }
  return output;
}

final class _CredentialUnavailable implements Exception {
  const _CredentialUnavailable();
}
