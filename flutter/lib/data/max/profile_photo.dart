import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/attachment_uri.dart';
import '../../core/errors.dart';
import 'max_client.dart';

/// Profile tickets have a stricter response shape than chat photos. No local
/// paths, attachment records, or message outbox entries are needed here.
Future<void> setOwnPhoto(
  MaxClient client, {
  required int owner,
  required Object session,
  required Uint8List png,
  required bool Function() active,
  http.Client? httpClient,
}) async {
  void check() {
    if (!active() ||
        owner <= 0 ||
        owner != client.myProfileId ||
        !identical(session, client.callSession)) {
      throw const MaxNotConnected('Profile changed');
    }
  }

  if (png.length < 24 ||
      png.length > 8 * 1024 * 1024 ||
      ByteData.sublistView(png).getUint32(0) != 0x89504e47) {
    throw const FormatException('Invalid profile image');
  }
  check();
  final reply = await client.requestPhotoUpload(count: 1, profile: true);
  check();
  final url = trustedAttachmentUri(reply['url']);
  if (url == null) throw const FormatException('Invalid photo ticket');

  Stream<List<int>> chunks() async* {
    for (var start = 0; start < png.length; start += 65536) {
      check();
      yield Uint8List.sublistView(
        png,
        start,
        (start + 65536).clamp(0, png.length),
      );
    }
  }

  final request =
      http.MultipartRequest('POST', url)
        ..followRedirects = false
        ..files.add(
          http.MultipartFile(
            'file',
            chunks(),
            png.length,
            filename: 'image.png',
          ),
        );
  final transport = httpClient ?? http.Client();
  String? token;
  try {
    final response = await transport
        .send(request)
        .timeout(const Duration(seconds: 45));
    check();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const FormatException('Photo upload failed');
    }
    final body = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 15),
    )) {
      check();
      if (body.length + chunk.length > 1024 * 1024) {
        throw const FormatException();
      }
      body.add(chunk);
    }
    final data = jsonDecode(utf8.decode(body.takeBytes()));
    if (data is! Map || data.containsKey('error_code')) {
      throw const FormatException();
    }
    final photos = data['photos'];
    final items =
        photos is Map
            ? photos.values
            : photos is List
            ? photos
            : const [];
    for (final photo in items) {
      final value = photo is Map ? photo['token'] : null;
      if (value is String && value.trim().isNotEmpty) {
        token = value;
        break;
      }
    }
  } finally {
    if (httpClient == null) transport.close();
  }
  if (token == null) throw const FormatException('Unconfirmed profile photo');
  check();
  await client.updateOwnProfile(
    owner: owner,
    session: session,
    photoToken: token,
  );
}
