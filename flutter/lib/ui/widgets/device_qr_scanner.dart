import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';

/// Returns a candidate for a separate confirmation on the signed-in device.
class DeviceQrScanner extends StatefulWidget {
  const DeviceQrScanner({super.key});

  @override
  State<DeviceQrScanner> createState() => _DeviceQrScannerState();
}

class _DeviceQrScannerState extends State<DeviceQrScanner>
    with WidgetsBindingObserver {
  bool _active =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool _done = false;
  String? _hint;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active != _active) setState(() => _active = active);
  }

  bool get _canScan =>
      mounted && !_done && _active && ModalRoute.of(context)?.isCurrent == true;

  void _showHint(String message) {
    if (_canScan && message != _hint) setState(() => _hint = message);
  }

  void _onDetect(BarcodeCapture frame) {
    if (!_canScan || frame.barcodes.isEmpty) return;
    // Count every label before checking its format, including duplicate codes.
    if (frame.barcodes.length != 1) {
      _showHint(uiText("Оставьте в кадре только один QR-код."));
      return;
    }
    final label = frame.barcodes.single;
    final code =
        label.format == BarcodeFormat.qrCode
            ? DeviceQrCode.tryParse(label.rawValue)
            : null;
    if (code == null) {
      _showHint(uiText("Нужен QR-код с экрана входа в MAX или MAXIM."));
      return;
    }
    _done = true;
    Navigator.pop(context, code);
  }

  Widget _camera() {
    if (_done || ModalRoute.isCurrentOf(context) != true) {
      return const ColoredBox(color: Colors.black);
    }
    // Keep the plugin mounted while the OS asks for permission. Its default
    // controller pauses a running camera and resumes it with the app.
    return ColoredBox(
      color: Colors.black,
      child: Visibility(
        visible: _active,
        maintainState: true,
        child: MobileScanner(
          onDetect: _onDetect,
          onDetectError:
              (_, __) => _showHint(
                uiText("Не удалось прочитать код. Наведите камеру ещё раз."),
              ),
          overlayBuilder:
              (_, __) => FractionallySizedBox(
                widthFactor: .82,
                heightFactor: .82,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white70, width: 2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
          errorBuilder:
              (_, error) => Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    error.errorCode == MobileScannerErrorCode.permissionDenied
                        ? uiText(
                          "Разрешите MAXIM доступ к камере в настройках телефона и снова откройте сканер.",
                        )
                        : uiText(
                          "Камера недоступна. Закройте сканер и попробуйте ещё раз.",
                        ),
                    style: const TextStyle(color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(uiText("Сканировать QR-код")),
        ),
      ),
      body: SafeArea(
        minimum: const EdgeInsets.symmetric(horizontal: 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 520 && box.maxHeight < 500;
                final width = box.maxWidth.clamp(0.0, wide ? 760.0 : 392.0);
                final size = (box.maxHeight * (wide ? .86 : .53)).clamp(
                  0.0,
                  wide ? width * .44 : width,
                );
                return SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Flex(
                    direction: wide ? Axis.horizontal : Axis.vertical,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        dimension: size,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: _camera(),
                        ),
                      ),
                      const SizedBox(width: 20, height: 20),
                      SizedBox(
                        width: wide ? width - size - 20 : width,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                _hint ??
                                    uiText(
                                      "Наведите камеру на QR-код на своём компьютере или телефоне.",
                                    ),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color:
                                      _hint == null
                                          ? colors.onSurface
                                          : colors.error,
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.shield_outlined,
                                      color: colors.primary,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        uiText(
                                          "Не сканируйте коды из сообщений. После подтверждения входа другое устройство получит доступ к вашим чатам.",
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
