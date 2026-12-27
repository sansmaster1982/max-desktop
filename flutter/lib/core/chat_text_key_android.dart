import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('maxim/chat_text_key');
const _outgoing = MethodChannel('maxim/outgoing_text_key');

bool get available => Platform.isAndroid && RootIsolateToken.instance != null;

Future<Uint8List?> derive(
  Uint8List password,
  Uint8List salt, {
  bool outgoing = false,
}) async {
  var expired = false;
  try {
    final channel = outgoing ? _outgoing : _channel;
    final request = channel.invokeMethod<Uint8List>('deriveV1', {
      'password': password,
      'salt': salt,
    });
    return await request
        .then<Uint8List?>((bytes) {
          if (bytes == null) return null;
          // Release engines can hand us a read-only view into a platform
          // response. Only retain a short, independently erasable buffer.
          final result =
              !expired && bytes.length == 32 ? Uint8List.fromList(bytes) : null;
          try {
            bytes.fillRange(0, bytes.length, 0);
          } on UnsupportedError {
            // The engine owns this read-only response.
          }
          return result;
        })
        .timeout(
          const Duration(seconds: 20),
          onTimeout: () {
            expired = true;
            return null;
          },
        );
  } on MissingPluginException {
    return null; // Includes Android before API 26.
  } on PlatformException {
    return null;
  } finally {
    password.fillRange(0, password.length, 0);
  }
}
