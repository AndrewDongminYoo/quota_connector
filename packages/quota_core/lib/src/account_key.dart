import 'dart:convert';

import 'package:crypto/crypto.dart';

String accountKey(
  List<int> secret,
  String provider,
  String user,
  String? workspace,
) {
  final message = jsonEncode(['account-v1', provider, user, workspace]);
  return Hmac(sha256, secret).convert(utf8.encode(message)).toString();
}
