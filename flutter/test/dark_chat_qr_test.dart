import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/dark_message.dart';

// Independent .NET Rfc2898DeriveBytes.Pbkdf2 + AesGcm vector used by the
// desktop client. Salt = bytes 0..15, nonce = bytes 16..27.
const _prefix = 'darkmessage://chat/1/';
const _vector =
    '$_prefix'
    'AQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhvUaoqttgyOikr7zZbG18nM5Y8S8o6p-'
    'gV2CRI26zzacYfJPmA6pgUQe8lXXh7FO_2KGJ0m1TiQESQ';
const _pin = '000042';
const _name = 'Чат 🦊';
const _phrase = ' Синтетика e\u0301 🔑 ';

void main() {
  test('opens the desktop QR without normalizing the password', () async {
    expect(DarkChatQr.isValid(_vector), isTrue);
    final result = await DarkChatQr.decode(' \r$_vector\t\n', _pin);
    expect(result, (name: _name, phrase: _phrase));
  });

  test('wrong PIN and altered tag fail with the same safe error', () async {
    final altered = _vector.replaceFirst('ESQ', 'EAA');
    expect(DarkChatQr.isValid(altered), isTrue);
    for (final (text, pin) in [(_vector, '000043'), (altered, _pin)]) {
      await expectLater(
        DarkChatQr.decode(text, pin),
        throwsA(
          isA<FormatException>()
              .having(
                (e) => e.message,
                'message',
                'Неверный PIN или QR-код повреждён.',
              )
              .having((e) => e.source, 'source', isNull),
        ),
      );
    }
  });

  test(
    'strict QR envelope rejects foreign URLs and unsupported formats',
    () async {
      for (final value in [
        '',
        'https://example.org/',
        '\ufeff$_vector',
        '$_vector\u00a0',
        '$_vector=',
        _vector.replaceFirst('-', '+'),
        _vector.replaceFirst('_', '/'),
        _vector.replaceFirst('_', '%5F'),
        _vector.replaceFirst('/1/', '/01/'),
        _vector.replaceFirst('/1/', '/2/'),
        _vector.replaceFirst('AQAB', 'AgAB'),
        _prefix + 'A' * 62,
        _prefix + 'A' * 65,
        _prefix + 'A' * 319,
      ]) {
        expect(DarkChatQr.isValid(value), isFalse);
        await expectLater(
          DarkChatQr.decode(value, _pin),
          throwsFormatException,
        );
      }
    },
  );

  test('PINs are exactly six ASCII digits and byte limits use UTF-8', () async {
    expect(DarkChatQr.generatePin(), matches(RegExp(r'^[0-9]{6}$')));
    for (final pin in ['12345', '１２３４５６', '+12345', '123456\n', '1234567']) {
      await expectLater(DarkChatQr.decode(_vector, pin), throwsFormatException);
      await expectLater(
        DarkChatQr.encode(_name, _phrase, pin),
        throwsFormatException,
      );
    }
    for (final (name, phrase) in [
      ('', ''),
      ('я' * 33, 'x'),
      ('', '🔑' * 33),
      ('a\nb', 'x'),
      ('', '\ud800'),
    ]) {
      await expectLater(
        DarkChatQr.encode(name, phrase, _pin),
        throwsFormatException,
      );
    }
  });

  test('cleans untrusted labels and truncates on a UTF-8 boundary', () {
    expect(DarkChatQr.safeTitle('\x00А\u202eБ\n  В'), 'АБ В');
    expect(DarkChatQr.safeTitle('Я' * 31 + '🦊'), 'Я' * 31);
    expect(utf8.encode(DarkChatQr.safeTitle('🦊' * 32)), hasLength(64));
  });

  test('exports compact Base64URL and round trips the largest payload', () async {
    final name = 'я' * 32;
    final phrase = '🔑' * 32;
    final qr = await DarkChatQr.encode('\t$name\r\n', phrase, _pin);
    expect(qr, startsWith(_prefix));
    expect(
      qr.substring(_prefix.length),
      matches(RegExp(r'^[A-Za-z0-9_-]{318}$')),
    );
    expect(await DarkChatQr.decode(qr, _pin), (name: name, phrase: phrase));
    // Optional reverse check with the sibling desktop checkout and its venv.
    if (Platform.environment['DARK_CHAT_QR_DESKTOP_PYTHON']
        case final String python) {
      final result = await Process.run(python, [
        '-B',
        '-c',
        'import sys\n'
            'from maxclient.core.dark_chat_qr import decode_chat_qr\n'
            'assert decode_chat_qr(sys.argv[1], sys.argv[2]) == tuple(sys.argv[3:])',
        qr,
        _pin,
        name,
        phrase,
      ], workingDirectory: Platform.environment['DARK_CHAT_QR_DESKTOP_DIR']);
      expect(result.exitCode, 0, reason: result.stderr.toString());
    }
  });
}
