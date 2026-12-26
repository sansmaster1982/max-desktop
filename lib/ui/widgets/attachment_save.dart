import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/attachment_name.dart';
import '../../core/private_media.dart';
import '../../l10n/strings.dart';
import 'windows_attachment_save.dart';

const _export = MethodChannel('maxim/attachment_export');

/// Only the system chooser selects a destination. No broad storage permission
/// or large platform-channel byte buffers are needed for downloaded files.
Future<bool> saveAttachment({
  required String? name,
  required bool Function() current,
  File? source,
  Uint8List? bytes,
}) async {
  if ((source == null) == (bytes == null)) throw ArgumentError();
  if (!current()) return false;
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
    return saveWindowsAttachment(
      name: name,
      source: source,
      bytes: bytes,
      current: current,
    );
  }
  PrivateMedia? staged;
  try {
    var safe = attachmentName(name);
    if (platform == TargetPlatform.iOS || bytes != null) {
      final cache = await getTemporaryDirectory();
      if (!current()) return false;
      staged = await PrivateMedia.create(
        cache: cache,
        name: safe,
        source: source,
        bytes: bytes,
      );
      safe = p.basename(staged.file.path);
    }
    if (!current()) return false;
    return await _export.invokeMethod<bool>('save', {
          'path': (staged?.file ?? source!).path,
          'name': safe,
        }) ==
        true;
  } finally {
    await staged?.dispose();
  }
}

Future<bool> confirmDecryptedCopy(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            title: Text(uiText("Сохранить без шифрования?")),
            content: Text(
              uiText(
                "Копия будет доступна без пароля в выбранном месте. Для локального хранения выберите папку на устройстве.",
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(uiText("Отмена")),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(uiText("Выбрать папку")),
              ),
            ],
          ),
    ) ==
    true;
