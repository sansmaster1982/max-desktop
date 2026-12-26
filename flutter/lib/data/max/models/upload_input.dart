import 'dart:io';
import 'dart:typed_data';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import 'attach.dart';

/// The label is never a path. DarkChat.dispatch binds this in-memory photo to
/// the protection mode confirmed in the preview before any file is created.
final class ClipboardImageInput extends UploadInput {
  static const maxBytes = 16 * 1024 * 1024;
  ClipboardImageInput(this.bytes, {required this.protected})
    : super(
        path: 'image.png',
        fileName: 'image.png',
        type: MaxAttachType.photo,
        mimeType: 'image/png',
      );
  final Uint8List bytes;
  final bool protected;
}

/// Temporary files created by DarkChat for in-memory media. On failure the
/// outbox can take ownership until upload succeeds. Picker files and encrypted
/// envelopes have separate lifetimes and must never be deleted this way.
sealed class TemporaryUploadInput extends UploadInput {
  TemporaryUploadInput({
    required super.path,
    required super.type,
    required super.fileName,
    required super.mimeType,
    super.width,
    super.height,
    super.durationMs,
  });

  bool _retained = false;
  bool get retained => _retained;
  void keepForRetry() => _retained = true;
}

/// One app-owned snapshot per attachment. The containing folder, not the
/// basename, carries the random ID: DarkChat uses the basename inside .darkm.
final class ResentFileInput extends TemporaryUploadInput {
  ResentFileInput({
    required super.path,
    required super.type,
    required super.fileName,
    required super.mimeType,
    super.width,
    super.height,
    super.durationMs,
  });

  static final _folder = RegExp(
    r'^maxim-resend-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  static bool isCopyPath(String? path) =>
      path != null && _folder.hasMatch(p.basename(p.dirname(path)));

  static Future<bool> owns(File file, Directory cache) async =>
      isCopyPath(file.path) &&
      p.dirname(file.parent.path) == cache.path &&
      p.normalize(file.path) == file.path &&
      await FileSystemEntity.type(file.parent.path, followLinks: false) ==
          FileSystemEntityType.directory &&
      await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file;

  static Future<void> remove(File file, Directory cache) async {
    if (await owns(file, cache)) {
      await file.delete();
      await file.parent.delete();
    }
  }
}

final class PastedPhotoInput extends TemporaryUploadInput {
  PastedPhotoInput(String path)
    : super(
        path: path,
        type: MaxAttachType.photo,
        fileName: 'image.png',
        mimeType: 'image/png',
      );
}

final class RecordedVoiceInput extends TemporaryUploadInput {
  RecordedVoiceInput({required super.path, required super.durationMs})
    : super(
        type: MaxAttachType.audio,
        fileName: 'voice.aac',
        mimeType: 'audio/aac',
      );
}

/// Описание локального файла, который пользователь хочет загрузить
/// и приложить к исходящему сообщению. Сам по себе не сериализуется —
/// `UploadRepository` берёт отсюда [path] и [type], затем создаёт
/// [MaxAttach] с уже выданным сервером token/fileId.
class UploadInput {
  final String path;
  final MaxAttachType type;
  final String? mimeType;
  final String? fileName;
  final int? width;
  final int? height;
  final int? durationMs;

  const UploadInput({
    required this.path,
    required this.type,
    this.mimeType,
    this.fileName,
    this.width,
    this.height,
    this.durationMs,
  });

  /// Сопоставляет расширение и MIME с [MaxAttachType]. Аудио-форматы
  /// перехватываются по расширению до того как MIME image/video отдаст
  /// неверный тип (например, `.ogg` иногда детектится как video).
  factory UploadInput.fromPath(String path) {
    final mime = lookupMimeType(path);
    final ext = p.extension(path).toLowerCase();
    const audioExts = {'.ogg', '.opus', '.m4a', '.aac', '.mp3', '.wav'};

    MaxAttachType type;
    if (audioExts.contains(ext)) {
      type = MaxAttachType.audio;
    } else if (mime != null && mime.startsWith('image/')) {
      type = MaxAttachType.photo;
    } else if (mime != null && mime.startsWith('video/')) {
      type = MaxAttachType.video;
    } else if (mime != null && mime.startsWith('audio/')) {
      type = MaxAttachType.audio;
    } else {
      type = MaxAttachType.file;
    }

    return UploadInput(
      path: path,
      type: type,
      mimeType: mime,
      fileName: p.basename(path),
    );
  }
}
