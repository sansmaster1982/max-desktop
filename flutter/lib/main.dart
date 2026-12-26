import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'app.dart';
import 'core/outgoing_files.dart';
import 'core/private_media.dart';
import 'data/local/windows_secure_queue.dart';
import 'l10n/language.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    installWindowsSecureQueue();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    VideoPlayerMediaKit.ensureInitialized(windows: true);
  }
  await initializeDateFormatting();
  await appLanguage.restore();
  await clearPrivateMediaCache();
  unawaited(OutgoingFiles.cleanExpired());
  runApp(const MaximApp());
}
