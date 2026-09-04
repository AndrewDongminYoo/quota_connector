import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http2/transport.dart';

import 'apns_credentials.dart';
import 'apns_delivery.dart';
import 'apns_request.dart';
import 'push_registration.dart';

abstract interface class ApnsHttp2Transport {
  Future<ApnsHttp2Response> send(ApnsRequest request);
}

final class ApnsHttp2Response {
  const ApnsHttp2Response({required this.statusCode, required this.body});

  final int statusCode;
  final List<int> body;

  @override
  String toString() => 'ApnsHttp2Response(statusCode: $statusCode)';
}

final class ApnsConnectionException implements Exception {
  const ApnsConnectionException();

  @override
  String toString() => 'ApnsConnectionException';
}

final class ApnsProtocolException implements Exception {
  const ApnsProtocolException();

  @override
  String toString() => 'ApnsProtocolException';
}

final class Http2ApnsDelivery implements ApnsDelivery {
  const Http2ApnsDelivery({
    ApnsHttp2Transport? transport,
    Duration timeout = _defaultTimeout,
  }) : _transport = transport ?? const SystemApnsHttp2Transport(),
       _timeout = timeout;

  final ApnsHttp2Transport _transport;
  final Duration _timeout;

  @override
  Future<ApnsDeliveryResult> send({
    required PushRegistration registration,
    required ApnsAuthorizationToken authorizationToken,
    required String body,
    required DateTime attemptedAt,
  }) async {
    try {
      final request = buildApnsRequest(
        registration: registration,
        authorizationToken: authorizationToken,
        body: body,
        attemptedAt: attemptedAt,
      );
      final response = await _transport.send(request).timeout(_timeout);
      if (response.statusCode == HttpStatus.ok) {
        return const ApnsDeliverySucceeded();
      }
      final reason = _apnsReason(response.body);
      if (reason == 'Unregistered') {
        return const ApnsDeliveryFailed(ApnsDeliveryFailure.unregistered);
      }
      if (reason != null) {
        return const ApnsDeliveryFailed(ApnsDeliveryFailure.rejected);
      }
      return const ApnsDeliveryFailed(ApnsDeliveryFailure.httpError);
    } on ApnsConnectionException {
      return const ApnsDeliveryFailed(ApnsDeliveryFailure.connectionError);
    } on TimeoutException {
      return const ApnsDeliveryFailed(ApnsDeliveryFailure.connectionError);
    } on ApnsPayloadTooLargeException {
      return const ApnsDeliveryFailed(ApnsDeliveryFailure.protocolError);
    } on ApnsProtocolException {
      return const ApnsDeliveryFailed(ApnsDeliveryFailure.protocolError);
    } on Object {
      return const ApnsDeliveryFailed(ApnsDeliveryFailure.protocolError);
    }
  }
}

final class SystemApnsHttp2Transport implements ApnsHttp2Transport {
  const SystemApnsHttp2Transport({Duration timeout = _defaultTimeout})
    : _timeout = timeout;

  final Duration _timeout;

  @override
  Future<ApnsHttp2Response> send(ApnsRequest request) async {
    SecureSocket? socket;
    ClientTransportConnection? connection;
    ClientTransportStream? stream;
    var outgoingClosed = false;
    try {
      socket = await SecureSocket.connect(
        request.host,
        443,
        supportedProtocols: const ['h2'],
        timeout: _timeout,
      );
      if (socket.selectedProtocol != 'h2') {
        throw const ApnsProtocolException();
      }
      connection = ClientTransportConnection.viaSocket(socket);
      stream = connection.makeRequest(
        request.headers.entries.map(_http2Header).toList(growable: false),
      );
      stream.outgoingMessages.add(
        DataStreamMessage(utf8.encode(request.body), endStream: true),
      );
      await stream.outgoingMessages.close().timeout(_timeout);
      outgoingClosed = true;
      return await _readResponse(stream, _timeout);
    } on ApnsConnectionException {
      rethrow;
    } on ApnsProtocolException {
      rethrow;
    } on SocketException catch (_) {
      throw const ApnsConnectionException();
    } on TlsException catch (_) {
      throw const ApnsConnectionException();
    } on TimeoutException catch (_) {
      throw const ApnsConnectionException();
    } on TransportException catch (_) {
      throw const ApnsProtocolException();
    } on Object catch (_) {
      throw const ApnsProtocolException();
    } finally {
      if (stream != null && !outgoingClosed) {
        await _closeOutgoing(stream, _timeout);
      }
      if (connection != null) {
        await _finishConnection(connection, _timeout);
      } else {
        socket?.destroy();
      }
    }
  }
}

const _maximumResponseBodyBytes = 4096;
const _defaultTimeout = Duration(seconds: 30);

Header _http2Header(MapEntry<String, String> entry) => Header(
  ascii.encode(entry.key),
  ascii.encode(entry.value),
  neverIndexed: entry.key == 'authorization',
);

int? _statusCode(List<Header> headers) {
  for (final header in headers) {
    if (ascii.decode(header.name) == ':status') {
      final value = ascii.decode(header.value);
      final statusCode = int.tryParse(value);
      if (statusCode == null) {
        throw const ApnsProtocolException();
      }
      return statusCode;
    }
  }
  return null;
}

String? _apnsReason(List<int> body) {
  try {
    final decoded = jsonDecode(utf8.decode(body));
    if (decoded case {'reason': final String reason}) {
      return reason;
    }
  } on Object {
    return null;
  }
  return null;
}

Future<ApnsHttp2Response> _readResponse(
  ClientTransportStream stream,
  Duration timeout,
) async {
  int? statusCode;
  final responseBody = <int>[];
  final completed = Completer<void>();
  late final StreamSubscription<StreamMessage> subscription;
  subscription = stream.incomingMessages.listen(
    (message) {
      if (completed.isCompleted) {
        return;
      }
      try {
        switch (message) {
          case HeadersStreamMessage():
            statusCode ??= _statusCode(message.headers);
          case DataStreamMessage():
            final remaining = _maximumResponseBodyBytes - responseBody.length;
            if (remaining > 0) {
              responseBody.addAll(message.bytes.take(remaining));
            }
        }
      } on Object catch (error, stackTrace) {
        completed.completeError(error, stackTrace);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!completed.isCompleted) {
        completed.completeError(error, stackTrace);
      }
    },
    onDone: () {
      if (!completed.isCompleted) {
        completed.complete();
      }
    },
    cancelOnError: true,
  );
  final timer = Timer(timeout, () {
    if (!completed.isCompleted) {
      completed.completeError(const ApnsConnectionException());
    }
  });
  try {
    await completed.future;
    final responseStatusCode = statusCode;
    if (responseStatusCode == null) {
      throw const ApnsProtocolException();
    }
    return ApnsHttp2Response(
      statusCode: responseStatusCode,
      body: responseBody,
    );
  } finally {
    timer.cancel();
    await _cancelIncoming(subscription, timeout);
  }
}

Future<void> _cancelIncoming(
  StreamSubscription<StreamMessage> subscription,
  Duration timeout,
) async {
  try {
    await subscription.cancel().timeout(timeout);
  } on Object {
    // Cleanup must not replace the primary safe category.
  }
}

Future<void> _closeOutgoing(
  ClientTransportStream stream,
  Duration timeout,
) async {
  try {
    await stream.outgoingMessages.close().timeout(timeout);
  } on Object {
    // Cleanup must not replace the primary safe category.
  }
}

Future<void> _finishConnection(
  ClientTransportConnection connection,
  Duration timeout,
) async {
  try {
    await connection.finish().timeout(timeout);
  } on Object {
    // Cleanup must not replace the primary safe category.
  }
}
