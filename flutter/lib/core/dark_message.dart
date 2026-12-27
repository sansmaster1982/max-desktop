import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:cryptography/dart.dart' show DartPbkdf2;
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'chat_text_key_stub.dart'
    if (dart.library.ui) 'chat_text_key_android.dart'
    as chat_key;
import 'native_message_key.dart';

part 'dark_chat_qr.dart';

class _ProviderUnavailable implements Exception {
  const _ProviderUnavailable();
}

/// A single outgoing v1 text packet. No draft or chat identifier is needed
/// while preparing it. A second caller cannot claim the same key and nonce.
final class PreparedDarkText {
  PreparedDarkText._(String phrase) {
    ready = _prepare(phrase);
  }

  final _headerBytes = DarkMessage._newHeader(DarkMessage._text);
  late final Future<void> ready;
  SecretKey? _key;
  bool _claimed = false;
  bool _disposed = false;
  bool get discarded => _disposed;

  Future<void> _prepare(String phrase) async {
    try {
      final key = await DarkMessage._outgoingKey(
        phrase,
        Uint8List.sublistView(_headerBytes, 2, 18),
      );
      if (_disposed) {
        key.destroy();
      } else {
        _key = key;
      }
    } catch (_) {
      // A draft may never be sent. Surface errors only to the sender.
      dispose();
    }
  }

  Future<String> seal(String text) async {
    if (_claimed || _disposed) throw DarkMessage._invalid;
    _claimed = true;
    try {
      if (text.length > 4096) throw DarkMessage._invalid;
      final data = DarkMessage._encode(text);
      if (data.length > 4096) throw DarkMessage._invalid;
      await ready;
      final key = _key;
      if (_disposed || key == null) throw DarkMessage._invalid;
      return base64Encode(await DarkMessage._sealBody(_headerBytes, data, key));
    } finally {
      dispose();
    }
  }

  void dispose() {
    _disposed = true;
    _key?.destroy();
    _key = null;
  }
}

/// Dark Message v1. No storage or network access. The version and type are
/// outside the authenticated body, so never use them to auto-open a file.
abstract final class DarkMessage {
  static const _version = 1;
  static const _text = 1, _image = 2, _document = 3;
  static const _header = 30, _tag = 16, _overhead = _header + _tag;
  static const _maxSuffix = 4, _maxName = 0xffff;
  static const _maxBase64 = 64 * 1024 * 1024;
  static const _maxText = _maxBase64 ~/ 4 * 3 - _overhead;
  static const maxFileBytes = 64 * 1024 * 1024;
  static const maxPayloadBytes =
      maxFileBytes + 2 + _maxName + _overhead + _maxSuffix;
  static const _invalid = FormatException(
    'Invalid Dark Message data or passphrase',
  );

  static PreparedDarkText prepareText(String passphrase) =>
      PreparedDarkText._(passphrase);

  static Future<SecretKey> _outgoingKey(String phrase, Uint8List salt) async {
    if (phrase.isEmpty) throw _invalid;
    if (chat_key.available && phrase.length <= 4096) {
      final bytes = await chat_key.derive(
        _encode(phrase),
        salt,
        outgoing: true,
      );
      if (bytes != null) {
        return SecretKeyData(bytes, overwriteWhenDestroyed: true);
      }
    }
    return Isolate.run(() => _key(phrase, salt, message: true));
  }

  static Future<String> encryptText(String text, String passphrase) {
    if (text.length <= 4096 &&
        chat_key.available &&
        utf8.encode(text).length <= 4096) {
      return prepareText(passphrase).seal(text);
    }
    return Isolate.run(() async {
      if (text.length > _maxText) throw _invalid;
      final data = _encode(text);
      if (data.length > _maxText) throw _invalid;
      return base64Encode(await _seal(_text, data, passphrase));
    });
  }

  static Future<String> decryptText(String text, String passphrase) async {
    // Only small chat bubbles use the serial Android background channel.
    // Keep the portable reader for files, large input and older runtimes.
    if (text.length <= 8192 &&
        passphrase.length <= 4096 &&
        chat_key.available) {
      try {
        return await _readText(text, passphrase, android: true);
      } on _ProviderUnavailable {
        // An authentication failure must never trigger a second attempt.
      }
    }
    return Isolate.run(() => _readText(text, passphrase));
  }

  static Future<String> _readText(
    String text,
    String passphrase, {
    bool android = false,
  }) async {
    final packet = _decodeBase64(text);
    final (_, data) = await _open(
      packet,
      passphrase,
      textOnly: true,
      android: android,
    );
    return _decode(data);
  }

  /// Photos are sent unmodified inside named documents.
  static Future<Uint8List> encryptDocument(
    String name,
    Uint8List data,
    String passphrase,
  ) async {
    if (data.length > maxFileBytes) throw _invalid;
    return Isolate.run(() {
      final filename = _encode(_basename(name));
      if (filename.length > _maxName) throw _invalid;
      final frame =
          Uint8List(2 + filename.length + data.length)
            ..[0] = filename.length >> 8
            ..[1] = filename.length & 0xff
            ..setRange(2, 2 + filename.length, filename)
            ..setRange(
              2 + filename.length,
              2 + filename.length + data.length,
              data,
            );
      return _seal(_document, frame, passphrase);
    });
  }

  /// The name is a dialog suggestion, never an authorized destination.
  static Future<({String name, Uint8List data})> decryptDocument(
    Uint8List payload,
    String passphrase,
  ) async {
    _checkSize(payload);
    return Isolate.run(() async {
      final (kind, bytes) = await _open(payload, passphrase);
      var data = bytes;
      String name;
      if (kind == _text) {
        _decode(data);
        name = 'message.txt';
      } else if (kind == _document) {
        final (filename, body) = _unframe(data);
        name = filename.isEmpty ? 'document.bin' : _suggestedName(filename);
        data = body;
      } else {
        var ext = _imageExtension(data);
        if (ext.isEmpty) {
          final (legacyName, body) = _unframe(data);
          if (legacyName.isNotEmpty) {
            ext = _imageExtension(body);
            if (ext.isNotEmpty) data = body;
          }
        }
        name = ext.isEmpty ? 'image.bin' : 'image$ext';
      }
      if (data.length > maxFileBytes) throw _invalid;
      return (name: name, data: data);
    });
  }

  /// For relaying an existing .darkm. Only accept a complete binary packet.
  static Future<void> validateEnvelope(
    Uint8List payload,
    String passphrase,
  ) async {
    _checkSize(payload);
    if (payload.first != _version) throw _invalid;
    return Isolate.run(() async {
      final (kind, bytes) = await _open(payload, passphrase, strict: true);
      var data = bytes;
      if (kind == _text) {
        if (data.contains(0) || _decode(data).isEmpty) throw _invalid;
      } else if (kind == _document || _imageExtension(data).isEmpty) {
        final end = _frameEnd(data);
        if (end > data.length) throw _invalid;
        final name = Uint8List.sublistView(data, 2, end);
        if (name.contains(0)) throw _invalid;
        _decode(name);
        data = Uint8List.sublistView(data, end);
        if (kind == _image && _imageExtension(data).isEmpty) throw _invalid;
      }
      if (data.length > maxFileBytes) throw _invalid;
    });
  }

  static void _checkSize(Uint8List payload) {
    if (payload.length < _overhead || payload.length > maxPayloadBytes) {
      throw _invalid;
    }
  }

  static Uint8List _encode(String value) {
    // Dart replaces isolated surrogates by default. Python rejects them.
    if (RegExp(r'\p{Cs}', unicode: true).hasMatch(value)) throw _invalid;
    return utf8.encode(value);
  }

  static String _decode(Uint8List bytes, {bool allowMalformed = false}) {
    try {
      final value = utf8.decode(bytes, allowMalformed: allowMalformed);
      // Utf8Decoder strips a leading BOM. In the plaintext it is significant.
      return _hasBom(bytes, 0) ? '\ufeff$value' : value;
    } on FormatException {
      throw _invalid;
    }
  }

  static Future<SecretKey> _key(
    String passphrase,
    Uint8List salt, {
    bool message = false,
  }) async {
    if (passphrase.isEmpty) throw _invalid;
    final encoded = _encode(passphrase);
    // _seal and _open already run off the UI thread here. Keep the separate
    // QR implementation unchanged. Android has its own background channel.
    if (message && NativeMessageKey.supported) {
      final raw = NativeMessageKey.derive(encoded, salt);
      if (raw != null) {
        encoded.fillRange(0, encoded.length, 0);
        return SecretKeyData(raw, overwriteWhenDestroyed: true);
      }
    }
    final password = SecretKeyData(encoded, overwriteWhenDestroyed: true);
    try {
      return await DartPbkdf2(
        macAlgorithm: Hmac.sha512(),
        iterations: NativeMessageKey.rounds,
        bits: NativeMessageKey.size * 8,
        pauseFrequency: 0, // Already running in a worker isolate.
      ).deriveKey(secretKey: password, nonce: salt);
    } finally {
      password.destroy();
    }
  }

  static Uint8List _newHeader(int kind) {
    final random = Random.secure();
    final header =
        Uint8List(_header)
          ..[0] = _version
          ..[1] = kind;
    for (var i = 2; i < _header; i++) {
      header[i] = random.nextInt(256);
    }
    return header;
  }

  static Future<Uint8List> _seal(
    int kind,
    Uint8List data,
    String passphrase,
  ) async {
    final header = _newHeader(kind);
    final key = await _key(
      passphrase,
      Uint8List.sublistView(header, 2, 18),
      message: true,
    );
    try {
      return await _sealBody(header, data, key);
    } finally {
      key.destroy();
    }
  }

  static Future<Uint8List> _sealBody(
    Uint8List header,
    Uint8List data,
    SecretKey key,
  ) async {
    final box = await AesGcm.with256bits().encrypt(
      data,
      secretKey: key,
      nonce: Uint8List.sublistView(header, 18, _header),
    );
    final packet = Uint8List(_overhead + data.length);
    return packet
      ..setRange(0, _header, header)
      ..setRange(_header, packet.length - _tag, box.cipherText)
      ..setRange(packet.length - _tag, packet.length, box.mac.bytes);
  }

  static Uint8List _decodeBase64(String value) {
    if (value.length < 60 || value.length > _maxBase64) throw _invalid;
    final compact = value.replaceAll(RegExp(r'[\x09-\x0d ]+'), '');
    var end = compact.length;
    while (end > 0 && compact.codeUnitAt(end - 1) == 61) {
      end--;
    }
    final input = compact.substring(0, end);
    // Dart also accepts percent escapes. They aren't part of the v1 format.
    if (RegExp(r'[^a-zA-Z0-9+/_-]').hasMatch(input)) throw _invalid;
    try {
      return base64Decode(base64.normalize(input));
    } on FormatException {
      throw _invalid;
    }
  }

  static bool _whitespace(int byte) => byte == 32 || (byte >= 9 && byte <= 13);

  static bool _hasBom(Uint8List data, int i) =>
      i + 2 < data.length &&
      data[i] == 0xef &&
      data[i + 1] == 0xbb &&
      data[i + 2] == 0xbf;

  static Uint8List _stripPrefix(Uint8List data) {
    var i = 0;
    while (i < data.length) {
      if (_whitespace(data[i])) {
        i++;
      } else if (_hasBom(data, i)) {
        i += 3;
      } else {
        break;
      }
    }
    return Uint8List.sublistView(data, i);
  }

  static Future<(int, Uint8List)> _open(
    Uint8List payload,
    String passphrase, {
    bool textOnly = false,
    bool strict = false,
    bool android = false,
  }) async {
    _checkSize(payload);
    var packet = _stripPrefix(payload);
    if (!textOnly && packet.isNotEmpty && packet.first != _version) {
      packet = _stripPrefix(_decodeBase64(String.fromCharCodes(packet)));
    }
    _checkSize(packet);
    final kind = packet[1];
    if (packet[0] != _version ||
        kind < _text ||
        kind > _document ||
        (textOnly && kind != _text)) {
      throw _invalid;
    }
    final salt = Uint8List.sublistView(packet, 2, 18);
    final SecretKey key;
    if (android && textOnly) {
      if (passphrase.isEmpty) throw _invalid;
      final bytes = await chat_key.derive(_encode(passphrase), salt);
      if (bytes == null) throw const _ProviderUnavailable();
      key = SecretKeyData(bytes, overwriteWhenDestroyed: true);
    } else {
      key = await _key(passphrase, salt, message: true);
    }
    final nonce = Uint8List.sublistView(packet, 18, _header);
    final cipher = AesGcm.with256bits();
    try {
      // A tag can end in whitespace. Authenticate all bytes before trying
      // any bounded transport suffix. Never strip a suffix for relay.
      for (var end = packet.length; end >= packet.length - _maxSuffix; end--) {
        final box = SecretBox(
          Uint8List.sublistView(packet, _header, end - _tag),
          nonce: nonce,
          mac: Mac(Uint8List.sublistView(packet, end - _tag, end)),
        );
        try {
          final clear = await cipher.decrypt(box, secretKey: key);
          return (kind, clear is Uint8List ? clear : Uint8List.fromList(clear));
        } on SecretBoxAuthenticationError {
          if (strict || end == _overhead || !_whitespace(packet[end - 1])) {
            break;
          }
        }
      }
      throw _invalid;
    } finally {
      key.destroy();
    }
  }

  static int _frameEnd(Uint8List data) =>
      data.length < 2 ? 2 : 2 + (data[0] << 8) + data[1];

  static (String, Uint8List) _unframe(Uint8List data) {
    final end = _frameEnd(data);
    if (end > data.length) return ('', data);
    final name = _decode(
      Uint8List.sublistView(data, 2, end),
      allowMalformed: true,
    );
    return (name, Uint8List.sublistView(data, end));
  }

  static String _imageExtension(Uint8List data) {
    final prefix = String.fromCharCodes(data.take(12));
    if (prefix.startsWith('\xff\xd8\xff')) return '.jpg';
    if (prefix.startsWith('\x89PNG\r\n\x1a\n')) return '.png';
    if (prefix.startsWith('GIF87a') || prefix.startsWith('GIF89a')) {
      return '.gif';
    }
    if (prefix.startsWith('BM')) return '.bmp';
    if (prefix.length == 12 &&
        prefix.startsWith('RIFF') &&
        prefix.startsWith('WEBP', 8)) {
      return '.webp';
    }
    if (prefix.length == 12 && prefix.startsWith('ftyp', 4)) {
      return switch (prefix.substring(8)) {
        'heic' || 'heix' => '.heic',
        'mif1' || 'heif' => '.heif',
        'avif' => '.avif',
        _ => '',
      };
    }
    return '';
  }

  static String _basename(String path) {
    final windows = path.replaceAll('/', '\\');
    if (windows.startsWith('\\\\') && windows.split('\\').length <= 4) {
      return '';
    }
    final separator = windows.lastIndexOf('\\');
    if (separator < 0 && windows.length >= 2 && windows[1] == ':') {
      return windows.substring(2);
    }
    return windows.substring(separator + 1);
  }

  static String _suggestedName(String value) {
    final normalized = unorm.nfkc(String.fromCharCodes(value.runes.take(1024)));
    var name = normalized
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[<>:"|?*\p{Cc}\p{Cf}\p{Cs}]', unicode: true), '_')
        .replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
    if (name.isEmpty) return 'download.bin';
    final device =
        name.split('.').first.replaceFirst(RegExp(r' +$'), '').toUpperCase();
    if (RegExp(
      r'^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|CLOCK\$|COM[1-9]|LPT[1-9])$',
    ).hasMatch(device)) {
      name = '_$name';
    }
    if (name.length <= 180) return name;
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 24 ? name.substring(dot) : '';
    var end = 180 - ext.length;
    if (name.codeUnitAt(end - 1) >> 10 == 0x36) end--; // High surrogate.
    return (name.substring(0, end) + ext).replaceFirst(RegExp(r'[ .]+$'), '');
  }
}
