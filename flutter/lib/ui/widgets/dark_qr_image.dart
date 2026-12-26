import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/dark_message.dart';
import 'windows_qr_image.dart';

/// Only select an image. Opening the camera and confirming the PIN are
/// separate UI actions, never side effects of importing a packet.
Future<String?> pickDarkQrImage() =>
    defaultTargetPlatform == TargetPlatform.windows
        ? readWindowsDarkQrImage()
        : readDarkQrImage(
          select:
              () => ImagePicker().pickImage(
                source: ImageSource.gallery,
                requestFullMetadata: false,
                maxWidth: 3072,
                maxHeight: 3072,
              ),
          // The image API works independently of the shared camera controller.
          analyze:
              (path) => MobileScannerPlatform.instance.analyzeImage(
                path,
                formats: const [BarcodeFormat.qrCode],
              ),
        );

Future<String?> readWindowsDarkQrImage({
  Future<XFile?> Function() select = selectWindowsQrImage,
}) => readDarkQrImage(
  select: select,
  analyze:
      (path) async => BarcodeCapture(
        barcodes: [
          for (final code in await readWindowsQrImage(path))
            Barcode(format: BarcodeFormat.qrCode, rawValue: code),
        ],
      ),
);

@visibleForTesting
Future<String?> readDarkQrImage({
  required Future<XFile?> Function() select,
  required Future<BarcodeCapture?> Function(String path) analyze,
}) async {
  final BarcodeCapture? capture;
  try {
    final image = await select();
    if (image == null) return null;
    capture = await analyze(image.path);
  } catch (_) {
    // Native errors may include the path, file name or scanner input.
    throw FormatException(
      uiText(
        "Не удалось прочитать изображение. Выберите другой снимок или введите пароль вручную.",
      ),
    );
  }
  final codes = capture?.barcodes.where(
    (b) => b.format == BarcodeFormat.qrCode,
  );
  if (codes != null && codes.length > 1) {
    throw FormatException(uiText("Выберите снимок с одним QR-кодом."));
  }
  final packet = codes?.firstOrNull?.rawValue;
  if (packet == null || !DarkChatQr.isValid(packet)) {
    throw FormatException(uiText("На снимке нет QR-кода пароля Dark Message."));
  }
  return packet;
}
