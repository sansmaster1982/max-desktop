import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';

import 'attachment_name.dart';

/// Returning false leaves the caller free to offer the normal save dialog.
abstract final class AndroidAttachmentActions {
  static const _channel = MethodChannel('maxim/attachment_actions');

  static Future<bool> saveToGallery({
    required String path,
    required String name,
    required String mimeType,
  }) => _invoke('saveToGallery', path, name, mimeType);

  static Future<bool> openDocument({
    required String path,
    required String name,
    required String mimeType,
  }) => _invoke('openDocument', path, name, mimeType);

  static Future<bool> _invoke(
    String method,
    String path,
    String name,
    String mimeType,
  ) async {
    if (defaultTargetPlatform != TargetPlatform.android || path.isEmpty) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(method, {
            'path': path,
            'name': attachmentName(name),
            'mimeType': mimeType,
          }) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
