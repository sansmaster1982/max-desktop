import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:zxing2/qrcode.dart' as zx;

Future<XFile?> selectWindowsQrImage() async {
  final selected = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
    lockParentWindow: true,
    allowCompression: false,
  );
  return selected?.xFiles.single;
}

/// Only decode the chosen image. Do not follow decoded URLs, use the camera,
/// add the document to the image cache or send it to a recognition service.
Future<List<String>> readWindowsQrImage(String path) async {
  final file = await File(path).open();
  final Uint8List bytes;
  try {
    final length = await file.length();
    if (length < 8 || length > 16 * 1024 * 1024) {
      throw const FormatException();
    }
    bytes = await file.read(length);
    if (bytes.length != length) throw const FormatException();
  } finally {
    await file.close();
  }
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (width, height) {
      if (width * height > 50000000 || width < 21 || height < 21) {
        throw const FormatException();
      }
      if (width >= height && width > 2048) {
        return const ui.TargetImageSize(width: 2048);
      }
      if (height > 2048) return const ui.TargetImageSize(height: 2048);
      return const ui.TargetImageSize();
    },
  );
  try {
    if (codec.frameCount != 1) throw const FormatException();
    final image = (await codec.getNextFrame()).image;
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) throw const FormatException();
      return compute(_scan, (image.width, image.height, rgba));
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

List<String> _scan((int, int, ByteData) input) {
  final (width, height, data) = input;
  final pixels = Int32List.view(
    data.buffer,
    data.offsetInBytes,
    width * height,
  );
  // Composite premultiplied pixels on white. The luminance conversion gives
  // red and blue equal weights, so RGBA works without swapping those channels.
  for (int i = 0; i < pixels.length; i++) {
    final alpha = pixels[i] >>> 24 & 255;
    if (alpha < 255) pixels[i] += (255 - alpha) * 0x010101;
  }
  final source = zx.RGBLuminanceSource(width, height, pixels);
  zx.Result? decode() {
    try {
      return zx.QRCodeReader().decode(
        zx.BinaryBitmap(zx.HybridBinarizer(source)),
        hints: zx.DecodeHints()..put(zx.DecodeHintType.tryHarder),
      );
    } on zx.ReaderException {
      return null;
    }
  }

  final first = decode();
  if (first == null) return const [];
  // zxing2 is a single-code reader. Mask the three finder patterns and scan
  // again so a second QR (even a duplicate) triggers the ambiguity check.
  final points = first.resultPoints;
  final version = first.version;
  if (points.length < 3 || version == null) throw const FormatException();
  final side = zx.ResultPoint.distance(points[0], points[1]);
  final radius = (side * 4 / (10 + 4 * version)).ceil();
  final gray = source.getMatrix();
  for (final point in points.take(3)) {
    final left = (point.x.floor() - radius).clamp(0, width);
    final right = (point.x.ceil() + radius).clamp(0, width);
    final top = (point.y.floor() - radius).clamp(0, height);
    final bottom = (point.y.ceil() + radius).clamp(0, height);
    for (var y = top; y < bottom; y++) {
      gray.fillRange(y * width + left, y * width + right, -1);
    }
  }
  final second = decode();
  return [first.text, if (second != null) second.text];
}
