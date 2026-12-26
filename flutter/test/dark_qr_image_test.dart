import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:maxim_messenger/ui/widgets/dark_qr_image.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

// Same synthetic desktop packet used by dark_chat_qr_test.dart.
const _packet =
    'darkmessage://chat/1/'
    'AQABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhvUaoqttgyOikr7zZbG18nM5Y8S8o6p-'
    'gV2CRI26zzacYfJPmA6pgUQe8lXXh7FO_2KGJ0m1TiQESQ';
const _path = '/private/test-only.png';

Barcode _qr(String? value) =>
    Barcode(format: BarcodeFormat.qrCode, rawValue: value);

Future<String?> _read(List<Barcode>? labels) => readDarkQrImage(
  select: () async => XFile(_path),
  analyze: (path) async {
    expect(path, _path);
    return labels == null ? null : BarcodeCapture(barcodes: labels);
  },
);

void main() {
  test('Cancelling the gallery skips recognition', () async {
    expect(
      await readDarkQrImage(
        select: () async => null,
        analyze: (_) async => fail('Cancelled image was analyzed'),
      ),
      isNull,
    );
  });

  test(
    'Passes exactly the selected Dark Message packet to the PIN UI',
    () async {
      expect(await _read([_qr(_packet)]), _packet);
    },
  );

  test('Rejects empty, unrelated, multiple and malformed codes', () async {
    for (final codes in <List<Barcode>?>[
      null,
      [],
      [_qr(null)],
      [_qr('https://example.org/')],
      [_qr(_packet.replaceFirst('/1/', '/2/'))],
      [_qr(_packet), _qr('https://example.org/')],
      [_qr(_packet), _qr(_packet)],
      [Barcode(format: BarcodeFormat.code128, rawValue: _packet)],
    ]) {
      await expectLater(_read(codes), throwsFormatException);
    }
  });

  test('Errors disclose neither paths nor scanner input', () async {
    for (final failedSelection in [true, false]) {
      await expectLater(
        readDarkQrImage(
          select: () async {
            if (failedSelection) throw const FormatException(_path);
            return XFile(_path);
          },
          analyze: (_) async => throw UnsupportedError(_packet),
        ),
        throwsA(
          isA<FormatException>()
              .having((e) => e.source, 'source', isNull)
              .having((e) => e.message, 'path', isNot(contains(_path)))
              .having((e) => e.message, 'packet', isNot(contains(_packet))),
        ),
      );
    }
  });
}
