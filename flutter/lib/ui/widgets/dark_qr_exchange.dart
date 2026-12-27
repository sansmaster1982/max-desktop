import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/dark_message.dart';
import 'device_qr_scanner.dart' show VisibleQrCamera;
import 'windows_attachment_save.dart';

bool get windowsDarkQr => defaultTargetPlatform == TargetPlatform.windows;

({String open, String save, String confirm}) get windowsQrLabels =>
    switch (uiLanguage) {
      'en' => (
        open: 'Open QR code from file',
        save: 'Save QR code',
        confirm: 'I remember the PIN. Save PNG',
      ),
      'es' => (
        open: 'Abrir QR desde archivo',
        save: 'Guardar código QR',
        confirm: 'Recuerdo el PIN. Guardar PNG',
      ),
      'pt' => (
        open: 'Abrir QR de um arquivo',
        save: 'Salvar código QR',
        confirm: 'Memorizei o PIN. Salvar PNG',
      ),
      'fr' => (
        open: 'Ouvrir un QR depuis un fichier',
        save: 'Enregistrer le QR',
        confirm: 'PIN mémorisé. Enregistrer le PNG',
      ),
      'uz' => (
        open: 'QR kodni fayldan ochish',
        save: 'QR kodni saqlash',
        confirm: 'PIN kodni eslab qoldim. PNG saqlash',
      ),
      'be' => (
        open: 'Адкрыць QR-код з файла',
        save: 'Захаваць QR-код',
        confirm: 'PIN запомнены. Захаваць PNG',
      ),
      _ => (
        open: 'Открыть QR-код из файла',
        save: 'Сохранить QR-код',
        confirm: 'Я запомнил PIN, сохранить PNG',
      ),
    };

Future<bool> _saveWindowsQr(Uint8List png, bool Function() current) =>
    saveWindowsAttachment(
      name: 'Dark-Message.png',
      bytes: png,
      current: current,
    );

// Draw only the encrypted packet. A screenshot of this page could include
// additional UI or a PIN. A white quiet zone survives dark-mode viewers.
Future<Uint8List> renderDarkQrPng(String packet) async {
  if (!DarkChatQr.isValid(packet)) throw const FormatException();
  final qr = QrPainter(
    data: packet,
    version: QrVersions.auto,
    errorCorrectionLevel: QrErrorCorrectLevel.M,
    gapless: true,
  );
  final recording = ui.PictureRecorder();
  final canvas = Canvas(recording)..drawColor(Colors.white, BlendMode.src);
  canvas.translate(96, 96);
  qr.paint(canvas, const Size.square(832));
  final picture = recording.endRecording();
  try {
    final image = await picture.toImage(1024, 1024);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException();
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

/// Only a Dark Message packet is accepted. A scanned URL is never opened.
class DarkQrScanner extends StatefulWidget {
  const DarkQrScanner({super.key});

  @override
  State<DarkQrScanner> createState() => _DarkQrScannerState();
}

class _DarkQrScannerState extends State<DarkQrScanner> {
  String? _hint;
  bool _done = false;
  void _onDetect(BarcodeCapture result) {
    if (_done || !mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final codes = result.barcodes.where(
      (b) => b.format == BarcodeFormat.qrCode,
    );
    if (codes.isEmpty) return;
    final raw = codes.length == 1 ? codes.first.rawValue : null;
    if (raw == null || !DarkChatQr.isValid(raw)) {
      final hint =
          codes.length > 1
              ? uiText("Оставьте в кадре один QR-код.")
              : uiText("Нужен QR-код пароля из Dark Message.");
      if (_hint != hint) setState(() => _hint = hint);
      return;
    }
    _done = true;
    Navigator.pop(context, raw);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(uiText("Сканировать QR-код"))),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: VisibleQrCamera(
                onDetect: _onDetect,
                errorBuilder:
                    (_, error) => Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          error.errorCode ==
                                  MobileScannerErrorCode.permissionDenied
                              ? uiText(
                                "Разрешите MAXIM доступ к камере в настройках телефона или введите пароль вручную.",
                              )
                              : uiText(
                                "Камера недоступна. Закройте сканер и введите пароль вручную.",
                              ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                _hint ??
                    uiText(
                      "Наведите камеру на QR-код пароля в MAXIM или Dark Message.",
                    ),
                textAlign: TextAlign.center,
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(uiText("Ввести пароль вручную")),
            ),
          ],
        ),
      ),
    );
  }
}

/// Do not display the PIN and the encrypted packet at the same time.
class DarkQrDisplay extends StatefulWidget {
  const DarkQrDisplay({
    super.key,
    required this.packet,
    required this.pin,
    this.isCurrent,
    this.savePng = _saveWindowsQr,
  });
  final String packet;
  final String pin;
  final bool Function()? isCurrent;
  final Future<bool> Function(Uint8List, bool Function()) savePng;

  @override
  State<DarkQrDisplay> createState() => _DarkQrDisplayState();
}

class _DarkQrDisplayState extends State<DarkQrDisplay> {
  static const _share = MethodChannel('maxim/dark_qr_share');
  bool _showPin = false;
  bool _closed = false;
  bool _confirmShare = false;
  bool _sharing = false;
  bool _savingWindows = false;
  String? _error;
  late final Timer _timeout;
  late final AppLifecycleListener _lifecycle;
  Timer? _hidePin;
  @override
  void initState() {
    super.initState();
    _timeout = Timer(const Duration(seconds: 90), _close);
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        // The Windows save dialog owns focus. PIN and QR are both hidden
        // until the dialog closes. The 90-second deadline still applies.
        if (!_savingWindows) _close();
      },
      onHide: windowsDarkQr ? _close : null,
      onPause: _close,
    );
  }

  void _close() {
    if (!mounted || _closed) return;
    setState(() => _closed = true);
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
  }

  void _toggle() {
    if (!(widget.isCurrent?.call() ?? true)) return _close();
    _hidePin?.cancel();
    setState(() => _showPin = !_showPin);
    if (_showPin) {
      _hidePin = Timer(const Duration(seconds: 8), () {
        if (mounted) setState(() => _showPin = false);
      });
    }
  }

  void _prepareShare() {
    if (!(widget.isCurrent?.call() ?? true)) return _close();
    _hidePin?.cancel();
    setState(() {
      _error = null;
      _confirmShare = true;
      _showPin = false;
    });
  }

  bool get _active =>
      mounted &&
      !_closed &&
      ModalRoute.of(context)?.isCurrent == true &&
      (widget.isCurrent?.call() ?? true);

  Future<void> _sendImage() async {
    if (_sharing || !_confirmShare || !_active) return;
    _hidePin?.cancel();
    setState(() {
      _showPin = false;
      _sharing = true;
      _error = null;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!_active) return;
      final png = await renderDarkQrPng(widget.packet);
      if (!_active) return;
      if (windowsDarkQr) {
        _savingWindows = true;
        final saved = await widget.savePng(png, () => _active);
        if (mounted && _active && saved) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(uiText("Готово"))));
        }
      } else {
        await _share.invokeMethod<void>('sharePng', png);
      }
    } catch (_) {
      if (_active) {
        setState(
          () =>
              _error =
                  windowsDarkQr
                      ? uiText("Не удалось сохранить копию.")
                      : uiText(
                        "Не удалось открыть меню отправки. Попробуйте ещё раз.",
                      ),
        );
      }
    } finally {
      _savingWindows = false;
      if (mounted && !_closed) setState(() => _sharing = false);
    }
  }

  @override
  void dispose() {
    _timeout.cancel();
    _hidePin?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_closed) return const SizedBox.shrink();
    final size = (MediaQuery.sizeOf(context).width - 40).clamp(150.0, 360.0);
    return Scaffold(
      appBar: AppBar(title: Text(uiText("Пароль чата"))),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_confirmShare) ...[
                  const Icon(Icons.lock_outline, size: 42),
                  const SizedBox(height: 16),
                  Text(
                    windowsDarkQr
                        ? windowsQrLabels.save
                        : uiText("Отправить QR-код пароля?"),
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    uiText(
                      "В картинке только зашифрованный пароль чата и его название. Сообщите PIN лично или по другому каналу. Не отправляйте его вместе с картинкой.",
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (!windowsDarkQr) ...[
                    const SizedBox(height: 12),
                    Text(
                      uiText(
                        "Запомните PIN до выбора получателя. При выходе из MAXIM это окно закроется. Новый QR получит другой PIN.",
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ],
                if (!_confirmShare || _showPin)
                  SizedBox.square(
                    dimension: _confirmShare ? 170 : size,
                    child:
                        _showPin
                            ? Center(
                              child: FittedBox(
                                child: Text(
                                  widget.pin,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.displayMedium?.copyWith(
                                    letterSpacing: 6,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            )
                            : QrImageView(
                              data: widget.packet,
                              backgroundColor: Colors.white,
                              padding: EdgeInsets.all(size * .08),
                              semanticsLabel: uiText("QR-код Dark Message"),
                            ),
                  ),
                const SizedBox(height: 20),
                if (!_confirmShare)
                  Text(
                    _showPin
                        ? uiText(
                          "Сообщите PIN собеседнику лично. Через 8 секунд он скроется.",
                        )
                        : uiText(
                          "Покажите QR собеседнику. После сканирования сообщите ему PIN отдельно.",
                        ),
                    textAlign: TextAlign.center,
                  ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: _sharing ? null : _toggle,
                  icon: Icon(
                    _showPin ? Icons.qr_code_2 : Icons.visibility_outlined,
                  ),
                  label: Text(
                    _showPin
                        ? (_confirmShare
                            ? uiText("Скрыть PIN")
                            : uiText("Вернуть QR-код"))
                        : uiText("Показать PIN"),
                  ),
                ),
                if (_confirmShare) ...[
                  OutlinedButton.icon(
                    onPressed: _sharing ? null : _sendImage,
                    icon: Icon(
                      windowsDarkQr ? Icons.save_alt : Icons.share_outlined,
                    ),
                    label: Text(
                      windowsDarkQr
                          ? windowsQrLabels.confirm
                          : uiText("Я запомнил PIN, выбрать получателя"),
                    ),
                  ),
                  TextButton(
                    onPressed:
                        _sharing
                            ? null
                            : () => setState(() {
                              _confirmShare = _showPin = false;
                              _error = null;
                            }),
                    child: Text(uiText("Назад к QR-коду")),
                  ),
                ] else if (!_showPin)
                  OutlinedButton.icon(
                    onPressed: _prepareShare,
                    icon: Icon(
                      windowsDarkQr ? Icons.save_alt : Icons.share_outlined,
                    ),
                    label: Text(
                      windowsDarkQr
                          ? windowsQrLabels.save
                          : uiText("Поделиться QR-кодом"),
                    ),
                  ),
                if (_error != null) Text(_error!, textAlign: TextAlign.center),
                Text(
                  uiText(
                    "Окно закроется через 90 секунд. Картинка останется действительной.",
                  ),
                  textAlign: TextAlign.center,
                ),
                TextButton(onPressed: _close, child: Text(uiText("Закрыть"))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DarkQrPin extends StatefulWidget {
  const DarkQrPin({super.key, required this.packet});
  final String packet;

  @override
  State<DarkQrPin> createState() => _DarkQrPinState();
}

class _DarkQrPinState extends State<DarkQrPin> {
  final _pin = TextEditingController();
  bool _busy = false;
  String? _error;
  late final AppLifecycleListener _lifecycle;
  int _epoch = 0;
  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onPause: () {
        _epoch++;
        _pin.clear();
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context);
        }
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    if (_busy || _pin.text.length != 6) return;
    final epoch = _epoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final value = await DarkChatQr.decode(widget.packet, _pin.text);
      if (!mounted ||
          epoch != _epoch ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (value.phrase.trim().isEmpty ||
          RegExp(r'[\x00\r\n]').hasMatch(value.phrase)) {
        throw const FormatException();
      }
      Navigator.pop(context, value);
    } catch (_) {
      if (!mounted || epoch != _epoch) return;
      setState(() {
        _busy = false;
        _pin.clear();
        _error = uiText("Проверьте PIN или отсканируйте код заново.");
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(uiText("PIN из Dark Message")),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          uiText(
            "Введите шесть цифр. Попросите отправителя сообщить PIN отдельно или нажмите «Показать PIN» на другом устройстве.",
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          autofocus: true,
          controller: _pin,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          obscureText: true,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          maxLength: 6,
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _read(),
          decoration: InputDecoration(
            labelText: 'PIN',
            errorText: _error,
            errorMaxLines: 3,
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(uiText("Отмена")),
      ),
      FilledButton(
        onPressed: !_busy && _pin.text.length == 6 ? _read : null,
        child: Text(uiText("Применить")),
      ),
    ],
  );
}
