part of 'dark_message.dart';

/// Dark Message chat QR v1. The PIN travels separately from the QR.
/// Treat the optional name as a display hint only, never as a chat ID.
abstract final class DarkChatQr {
  static const _prefix = 'darkmessage://chat/1/';
  static const _kdf = 1;
  static const _header = 29, _tag = 16;
  static const _maxName = 64, _maxPhrase = 128;
  static FormatException get _invalid =>
      FormatException(uiText("Повреждённый QR-код чата Dark Message."));
  static FormatException get _invalidPhrase => FormatException(
    uiText("Для QR-кода нужен пароль от 1 до 128 байт в UTF-8."),
  );
  static final _pin = RegExp(r'^[0-9]{6}$');
  static final _payload = RegExp(r'^[A-Za-z0-9_-]{63,318}$');
  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  static String generatePin() =>
      Random.secure().nextInt(1000000).toString().padLeft(6, '0');

  static String generatePassword() {
    final random = Random.secure();
    return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
  }

  /// Remove control and direction characters and truncate at a UTF-8 boundary.
  static String safeTitle(String value) {
    final clean =
        value
            .replaceAll(RegExp(r'\s+'), ' ')
            .replaceAll(RegExp(r'\p{C}', unicode: true), '')
            .trim();
    final bytes = utf8.encode(clean);
    if (bytes.length <= _maxName) return clean;
    var end = _maxName;
    while ((bytes[end] & 0xc0) == 0x80) {
      end--;
    }
    return utf8.decode(Uint8List.sublistView(bytes, 0, end)).trimRight();
  }

  // Only these four characters are ignored by the desktop codec.
  static String _trim(String value) =>
      value.replaceAll(RegExp(r'^[ \t\r\n]+|[ \t\r\n]+$'), '');

  static void _checkPin(String pin) {
    if (!_pin.hasMatch(pin)) {
      throw FormatException(
        uiText("PIN должен содержать ровно 6 цифр от 0 до 9."),
      );
    }
  }

  /// Structural check before prompting for the PIN. No key derivation here.
  static bool isValid(String text) {
    try {
      _parse(text);
      return true;
    } on FormatException {
      return false;
    }
  }

  static Uint8List _parse(String text) {
    if (text.length > 600) throw _invalid;
    final wire = _trim(text);
    if (!wire.startsWith(_prefix)) throw _invalid;
    final encoded = wire.substring(_prefix.length);
    // Exactly 47..238 decoded bytes, without padding or percent escapes.
    if (!_payload.hasMatch(encoded) || encoded.length % 4 == 1) throw _invalid;
    try {
      final body = base64Decode(base64.normalize(encoded));
      if (body.first == _kdf) return body;
    } on FormatException {
      // Do not expose scanner input in a decoder exception.
      throw _invalid;
    }
    throw _invalid;
  }

  static List<int> _aad(Uint8List header) => [
    ...'darkmessage-qr-v1'.codeUnits,
    ...header,
  ];

  static Future<String> encode(String name, String phrase, String pin) async {
    _checkPin(pin);
    if (phrase.isEmpty || phrase.length > _maxPhrase) throw _invalidPhrase;
    final title = _trim(name);
    if (title.length > _maxName || _control.hasMatch(title)) throw _invalid;
    final label = DarkMessage._encode(title);
    final password = DarkMessage._encode(phrase);
    if (label.length > _maxName) throw _invalid;
    if (password.length > _maxPhrase) throw _invalidPhrase;
    return Isolate.run(() async {
      final random = Random.secure();
      final header = Uint8List(_header)..[0] = _kdf;
      for (var i = 1; i < _header; i++) {
        header[i] = random.nextInt(256);
      }
      final key = await DarkMessage._key(
        pin,
        Uint8List.sublistView(header, 1, 17),
      );
      try {
        final box = await AesGcm.with256bits().encrypt(
          [label.length, ...label, ...password],
          secretKey: key,
          nonce: Uint8List.sublistView(header, 17),
          aad: _aad(header),
        );
        final body = [...header, ...box.cipherText, ...box.mac.bytes];
        return _prefix + base64UrlEncode(body).replaceAll('=', '');
      } finally {
        key.destroy();
      }
    });
  }

  static Future<({String name, String phrase})> decode(
    String text,
    String pin,
  ) async {
    final body = _parse(text);
    _checkPin(pin);
    return Isolate.run(() async {
      final header = Uint8List.sublistView(body, 0, _header);
      final end = body.length - _tag;
      final box = SecretBox(
        Uint8List.sublistView(body, _header, end),
        nonce: Uint8List.sublistView(header, 17),
        mac: Mac(Uint8List.sublistView(body, end)),
      );
      final key = await DarkMessage._key(
        pin,
        Uint8List.sublistView(header, 1, 17),
      );
      try {
        final clear = await AesGcm.with256bits().decrypt(
          box,
          secretKey: key,
          aad: _aad(header),
        );
        final plain = clear is Uint8List ? clear : Uint8List.fromList(clear);
        final start = 1 + plain.first;
        if (plain.first > _maxName ||
            start >= plain.length ||
            plain.length - start > _maxPhrase) {
          throw _invalid;
        }
        final name = _trim(
          DarkMessage._decode(Uint8List.sublistView(plain, 1, start)),
        );
        if (_control.hasMatch(name)) throw _invalid;
        final phrase = DarkMessage._decode(Uint8List.sublistView(plain, start));
        return (name: name, phrase: phrase);
      } on SecretBoxAuthenticationError {
        throw FormatException(uiText("Неверный PIN или QR-код повреждён."));
      } on FormatException {
        throw _invalid;
      } finally {
        key.destroy();
      }
    });
  }
}
