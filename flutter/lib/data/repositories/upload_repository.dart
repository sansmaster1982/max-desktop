import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:logger/logger.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:msgpack_dart/msgpack_dart.dart' as msgpack;

import '../../core/attachment_uri.dart';
import '../../core/errors.dart';
import '../local/database.dart';
import '../max/max_client.dart';
import '../max/models/attach.dart';
import '../max/models/upload_input.dart';
import '../max/models/wire_int.dart';

/// Ошибка на стадии аплоада: либо протокол MAX не дал URL, либо HTTP-сервер
/// вернул не-2xx, либо в теле ответа не нашлось токена. Наследуется от
/// [MaxError], чтобы вызывающий код мог ловить общим catch.
class UploadError extends MaxError {
  const UploadError(
    super.message, {
    this.issue = UploadIssue.unknown,
    this.httpStatus,
  });

  final UploadIssue issue;
  final int? httpStatus;

  @override
  String toString() => 'UploadError: $message';
}

/// Не сохраняем текст исключения. В нём могут быть подписанный URL,
/// путь к личному файлу или тело ответа MAX.
UploadIssue classifyUploadError(Object error) => switch (error) {
  UploadError() => error.issue,
  MaxNotConnected() ||
  SocketException() ||
  http.ClientException() => UploadIssue.connection,
  MaxTimeout() || TimeoutException() => UploadIssue.timeout,
  MaxRejected() => UploadIssue.rejected,
  FileSystemException() => UploadIssue.missing,
  _ => UploadIssue.unknown,
};

UploadError get _disconnected =>
    UploadError(uiText("Соединение прервано"), issue: UploadIssue.connection);

/// A raw POST with a known length. Feed the HTTP client one block at a time
/// so a video or an encrypted document doesn't need another full-size copy.
final class _RawRequest extends http.BaseRequest {
  _RawRequest(Uri uri, this.body, int size) : super('POST', uri) {
    contentLength = size;
    followRedirects = false;
  }

  final Stream<List<int>> body;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(body);
  }
}

/// Upload and persist confirmed attachment IDs before sending the message.
class UploadRepository {
  UploadRepository({
    required this.client,
    required this.db,
    http.Client? httpClient,
    Logger? logger,
    this.audioReadyTimeout = const Duration(seconds: 90),
    this.attachmentReadyTimeout = const Duration(seconds: 90),
  }) : _http = httpClient ?? http.Client(),
       _log = logger ?? Logger();

  final MaxClient client;
  final AppDatabase db;
  final http.Client _http;
  final Logger _log;
  final Duration audioReadyTimeout;
  final Duration attachmentReadyTimeout;

  /// Заливает файл и возвращает обновлённый [MaxAttach] со статусом
  /// `uploaded` и проставленным token/fileId. [attachRowId] — id уже
  /// существующей строки в attachments (status=uploading). Прогресс
  /// эмитится в диапазоне 0..1.
  Future<MaxAttach> upload(
    UploadInput input,
    int attachRowId, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0);

    if (input.type != MaxAttachType.photo &&
        input.type != MaxAttachType.sticker) {
      return _uploadRaw(input, attachRowId, onProgress);
    }

    // Only photos use a multipart "file" field and a token in the response.
    // The local path and user-supplied filename are not needed by this route.
    final epoch = client.connectionEpoch;
    var stopped = false;
    void checkConnection() {
      if (stopped || !client.isConnected || client.connectionEpoch != epoch) {
        throw _disconnected;
      }
    }

    checkConnection();
    final file = File(input.path);
    final size = await file.length();
    if (size == 0) {
      throw UploadError(uiText("Файл пуст"), issue: UploadIssue.missing);
    }
    checkConnection();
    final photo = input.type == MaxAttachType.photo;
    final reply =
        photo
            ? await client.requestPhotoUpload(count: 1, profile: false)
            : await client.requestFileUpload(count: 1);
    checkConnection();
    final url = trustedAttachmentUri(_extractUploadUrl(reply));
    if (url == null) {
      throw UploadError(
        uiText("Нет адреса загрузки фото"),
        issue: UploadIssue.invalidTicket,
      );
    }

    final http.BaseRequest request;
    final bytes = _chunks(file, size, checkConnection);
    if (photo) {
      final extension =
          RegExp(r'\.[a-z0-9]{1,5}$')
              .firstMatch((input.fileName ?? input.path).toLowerCase())
              ?.group(0) ??
          '.jpg';
      request =
          http.MultipartRequest('POST', url)
            ..followRedirects = false
            ..files.add(
              http.MultipartFile(
                'file',
                bytes,
                size,
                filename: 'image$extension',
              ),
            );
    } else {
      final name = Uri.encodeComponent(input.fileName ?? 'file');
      request =
          _RawRequest(url, bytes, size)
            ..headers['Content-Type'] = 'application/octet-stream'
            ..headers['Content-Disposition'] = 'attachment; filename=$name';
    }

    late final String token;
    try {
      onProgress?.call(0.15);
      checkConnection();
      final response = await _http
          .send(request)
          .timeout(const Duration(seconds: 60));
      final body = await _readResponse(response, raw: false);
      onProgress?.call(0.7);
      final confirmed = _photoToken(body);
      if (confirmed == null) {
        throw UploadError(
          uiText("MAX не подтвердил загрузку фото"),
          issue: UploadIssue.processing,
        );
      }
      token = confirmed;
      checkConnection();
    } on TimeoutException {
      throw UploadError(
        uiText("Истекло время загрузки фото"),
        issue: UploadIssue.timeout,
      );
    } on http.ClientException {
      _log.w('Photo upload HTTP send failed');
      throw _disconnected;
    } finally {
      stopped = true;
    }
    await db.updateAttach(
      attachRowId,
      status: MaxAttachStatus.uploaded,
      token: token,
      progress: 1,
    );
    onProgress?.call(1);
    return MaxAttach(
      rowId: attachRowId,
      type: input.type,
      status: MaxAttachStatus.uploaded,
      token: token,
      mimeType: input.mimeType,
      size: size,
      width: input.width,
      height: input.height,
      localPath: input.path,
      fileName: input.fileName,
      progress: 1,
    );
  }

  Stream<List<int>> _chunks(
    File file,
    int size,
    void Function() checkConnection,
  ) async* {
    checkConnection();
    var sent = 0;
    await for (final chunk in file.openRead(0, size)) {
      checkConnection();
      sent += chunk.length;
      yield chunk;
    }
    if (sent != size) {
      throw UploadError(
        uiText("Файл изменился при загрузке"),
        issue: UploadIssue.incomplete,
      );
    }
  }

  // op 82/87 supplies the ID. HTTP confirms the byte range, then op 136
  // confirms processing. A successful POST may have an empty body.
  Future<MaxAttach> _uploadRaw(
    UploadInput input,
    int row,
    void Function(double)? progress,
  ) async {
    final epoch = client.connectionEpoch;
    var stopped = false;
    void checkConnection() {
      if (stopped || !client.isConnected || client.connectionEpoch != epoch) {
        throw _disconnected;
      }
    }

    checkConnection();
    final audio = input.type == MaxAttachType.audio;
    final document = input.type == MaxAttachType.file;
    final kind =
        audio
            ? 'аудио'
            : document
            ? 'файла'
            : 'видео';
    final file = File(input.path);
    final size = await file.length();
    if (size == 0) {
      throw UploadError(
        audio ? uiText("Пустая запись") : uiText("Файл пуст"),
        issue: UploadIssue.missing,
      );
    }
    checkConnection();
    final reply = await switch (input.type) {
      MaxAttachType.audio => client.requestAudioUpload(),
      MaxAttachType.file => client.requestFileUpload(),
      MaxAttachType.video || MaxAttachType.videoMsg => client
          .requestVideoUpload(
            videoMessage: input.type == MaxAttachType.videoMsg,
          ),
      _ =>
        throw UploadError(
          uiText("Неверный тип файла"),
          issue: UploadIssue.invalidTicket,
        ),
    };
    checkConnection();
    final info = reply['info'];
    final ticket = info is List && info.isNotEmpty ? info.first : null;
    if (ticket is! Map) {
      throw UploadError(
        uiText("Нет данных загрузки {0}", [uiText(kind)]),
        issue: UploadIssue.invalidTicket,
      );
    }
    final uri = trustedAttachmentUri(ticket['url']);
    final token = document ? null : ticket['token'];
    final rawId =
        document
            ? ticket['fileId']
            : ticket['videoId'] ?? (audio ? ticket['audioId'] : null);
    final id = maxWireInt(rawId);
    if (uri == null ||
        (!document && (token is! String || token.isEmpty)) ||
        id == null ||
        id == 0) {
      throw UploadError(
        uiText("Неверные данные загрузки {0}", [uiText(kind)]),
        issue: UploadIssue.invalidTicket,
      );
    }
    final name = Uri.encodeComponent(
      input.fileName ?? (audio ? 'voice.aac' : 'file'),
    );
    final mime = input.mimeType;
    final request =
        _RawRequest(uri, _chunks(file, size, checkConnection), size)
          ..headers['Content-Type'] =
              mime != null &&
                      mime.isNotEmpty &&
                      (!audio || mime.startsWith('audio/'))
                  ? mime
                  : 'application/octet-stream'
          ..headers['Content-Disposition'] = 'attachment; filename=$name'
          ..headers['Content-Range'] = 'bytes 0-${size - 1}/$size';

    // Register before POST, including for a rejection or a very fast server.
    final ready = Completer<UploadIssue?>();
    void finish(UploadIssue? issue) {
      if (!ready.isCompleted) ready.complete(issue);
    }

    final processingError = UploadError(
      document
          ? uiText("MAX не обработал файл")
          : uiText("MAX не обработал {0}", [uiText(kind)]),
      issue: UploadIssue.processing,
    );
    final events =
        audio
            ? client.audioReady
                .where((event) => event.audioId == id)
                .map((event) => event.success)
            : client.uploadReady(document ? 'fileId' : 'videoId', id);
    final notification = events.listen(
      (success) => finish(success ? null : UploadIssue.processing),
      onDone: () => finish(UploadIssue.connection),
    );
    final connection = client.connectionState.listen((state) {
      if (state != MaxConnectionState.connected) finish(UploadIssue.connection);
    });
    try {
      progress?.call(0.15);
      checkConnection();
      final response = await _http
          .send(request)
          .timeout(const Duration(seconds: 60));
      final body = await _readResponse(response, raw: true);
      _checkRawResponse(response, body, size, kind);
      checkConnection();
      progress?.call(0.7);
      final timeout =
          audio
              ? audioReadyTimeout
              : document
              ? attachmentReadyTimeout
              : Duration(
                milliseconds: (attachmentReadyTimeout.inMilliseconds +
                        size * 500 ~/ (1024 * 1024))
                    .clamp(0, 1800000),
              );
      final issue = await ready.future.timeout(timeout);
      if (issue == UploadIssue.connection) throw _disconnected;
      if (issue != null) throw processingError;
      checkConnection();
    } on Exception catch (error) {
      final issue = classifyUploadError(error);
      if (!issue.transient) rethrow;
      // Явный отказ op 136 до обрыва POST исключает автоматический повтор.
      if (ready.isCompleted && await ready.future == UploadIssue.processing) {
        throw processingError;
      }
      if (issue == UploadIssue.timeout) {
        throw UploadError(
          uiText("Истекло время загрузки {0}", [uiText(kind)]),
          issue: issue,
        );
      }
      throw _disconnected;
    } finally {
      stopped = true;
      await notification.cancel();
      await connection.cancel();
    }
    if (!client.isConnected || client.connectionEpoch != epoch) {
      throw _disconnected;
    }
    final uploaded = MaxAttach(
      rowId: row,
      type: input.type,
      status: MaxAttachStatus.uploaded,
      token: token,
      fileId: id,
      mimeType: input.mimeType,
      size: size,
      width: input.width,
      height: input.height,
      durationMs: input.durationMs,
      localPath: input.path,
      fileName: input.fileName,
      progress: 1,
    );
    await db.updateAttach(
      row,
      status: uploaded.status,
      token: token,
      fileId: id,
      progress: 1,
    );
    progress?.call(1);
    return uploaded;
  }

  Future<Uint8List> _readResponse(
    http.StreamedResponse response, {
    required bool raw,
  }) async {
    final code = response.statusCode;
    final accepted =
        raw ? code == 200 || code == 201 : code >= 200 && code < 300;
    if (!accepted) {
      // Ошибка чтения страницы отказа не должна вызвать повтор запроса.
      try {
        await response.stream
            .listen(null, onError: (_) {})
            .cancel()
            .timeout(const Duration(seconds: 15));
      } catch (_) {
        // Уже известен HTTP-статус.
      }
      throw UploadError(
        'HTTP $code',
        issue: UploadIssue.http,
        httpStatus: code,
      );
    }
    return response.stream.toBytes().timeout(const Duration(seconds: 15));
  }

  void _checkRawResponse(
    http.StreamedResponse response,
    Uint8List body,
    int size,
    String kind,
  ) {
    final code = response.statusCode;
    final range = response.headers['range'] ?? '';
    final match = RegExp(
      r'(?:^|,)\s*(?:bytes[= ]+)?0-(\d+)',
      caseSensitive: false,
    ).firstMatch(range);
    final last =
        int.tryParse(response.headers['x-last-known-byte'] ?? '') ??
        int.tryParse(match?.group(1) ?? '');
    if ((last == null && code == 201) || (last != null && last + 1 < size)) {
      throw UploadError(
        kind == 'аудио'
            ? uiText("Запись загружена не полностью")
            : uiText("Файл загружен не полностью"),
        issue: UploadIssue.incomplete,
      );
    }
    if (body.isNotEmpty) {
      Object? result;
      try {
        result = jsonDecode(utf8.decode(body));
      } on FormatException {
        // The service does not require a JSON reply for this endpoint.
      }
      if (result is Map && result.containsKey('error_code')) {
        throw UploadError(
          uiText("MAX отклонил загрузку {0}", [uiText(kind)]),
          issue: UploadIssue.rejected,
        );
      }
    }
  }

  String? _extractUploadUrl(Map<String, dynamic> resp) {
    for (final key in const ['url', 'uploadUrl', 'endpoint']) {
      final v = resp[key];
      if (v is String && v.isNotEmpty) return v;
    }
    for (final listKey in const ['info', 'urls', 'upload', 'uploads']) {
      final lst = resp[listKey];
      if (lst is List && lst.isNotEmpty) {
        final first = lst.first;
        if (first is String && first.isNotEmpty) return first;
        if (first is Map) {
          for (final k in const ['url', 'uploadUrl', 'endpoint']) {
            final v = first[k];
            if (v is String && v.isNotEmpty) return v;
          }
        }
      }
    }
    // Иногда payload приходит вложенным в result/data.
    for (final wrapKey in const ['result', 'data', 'response']) {
      final w = resp[wrapKey];
      if (w is Map) {
        final inner = w.map((k, v) => MapEntry(k.toString(), v));
        final nested = _extractUploadUrl(inner);
        if (nested != null) return nested;
      }
    }
    return null;
  }

  /// Only accept a real string token. An error, file ID or arbitrary text
  /// does not authorize an outgoing PHOTO.
  String? _photoToken(Uint8List body) {
    Object? payload;
    try {
      payload = jsonDecode(utf8.decode(body));
    } on FormatException {
      if (body.isEmpty ||
          !((body.first & 0xf0) == 0x80 ||
              body.first == 0xde ||
              body.first == 0xdf)) {
        return null;
      }
      try {
        payload = msgpack.deserialize(body);
      } catch (_) {
        return null;
      }
    }
    if (payload is! Map) return null;
    if (payload.containsKey('error_code')) {
      throw UploadError(
        uiText("MAX отклонил загрузку фото"),
        issue: UploadIssue.rejected,
      );
    }
    String? asToken(Object? value) =>
        value is String && value.isNotEmpty ? value : null;
    final photos = payload['photos'];
    final items =
        photos is Map
            ? photos.values
            : photos is List
            ? photos
            : const [];
    for (final photo in items) {
      if (photo is Map) {
        final token = asToken(photo['token']);
        if (token != null) return token;
      }
    }
    final token = asToken(payload['photoToken']) ?? asToken(payload['token']);
    if (token != null) return token;
    final result = payload['result'];
    if (result is! Map) return null;
    final tokens = result['tokens'];
    if (tokens is List && tokens.isNotEmpty) return asToken(tokens.first);
    final files = result['uploadedFiles'];
    if (files is List && files.isNotEmpty && files.first is Map) {
      return asToken(files.first['token']);
    }
    return null;
  }

  void close() {
    _http.close();
  }
}
