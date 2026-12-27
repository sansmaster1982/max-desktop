import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';

/// Both scanners can remain mounted behind the lock screen. The plugin's
/// automatic resume runs before the first frame, when the previous route may
/// still look visible. Start only after the app has applied its lock policy.
class VisibleQrCamera extends StatefulWidget {
  const VisibleQrCamera({
    super.key,
    required this.onDetect,
    required this.errorBuilder,
    this.onDetectError,
    this.overlayBuilder,
  });

  final ValueChanged<BarcodeCapture> onDetect;
  final void Function(Object, StackTrace)? onDetectError;
  final Widget Function(BuildContext, MobileScannerException) errorBuilder;
  final LayoutWidgetBuilder? overlayBuilder;

  @override
  State<VisibleQrCamera> createState() => _VisibleQrCameraState();
}

class _VisibleQrCameraState extends State<VisibleQrCamera>
    with WidgetsBindingObserver {
  final _camera = MobileScannerController(autoStart: false);
  bool _visible = false;
  bool _accept = false;
  bool _queued = false;
  Future<void> _pending = Future.value();
  bool get _active =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.of(context) && ModalRoute.isCurrentOf(context) == true;
    if (!_visible) _accept = false;
    _afterFrame();
  }

  void _afterFrame() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _queued = false;
      _accept = _active && _visible;
      if (_accept) {
        _enqueue(() async {
          if (mounted && _accept) await _camera.start();
        });
      } else if (_active) {
        _stop();
      }
    });
  }

  // Never let a pending permission check race a stop or a replacement start.
  void _enqueue(Future<void> Function() operation) {
    _pending = _pending.then((_) async {
      try {
        await operation();
      } on Exception catch (error, stack) {
        if (mounted && _accept) widget.onDetectError?.call(error, stack);
        _accept = false;
      }
    });
  }

  void _stop() => _enqueue(_camera.stop);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _accept = false;
    if (state == AppLifecycleState.resumed) {
      _afterFrame();
    } else if (state != AppLifecycleState.inactive || _camera.value.isRunning) {
      // A permission sheet temporarily takes focus during the first start.
      _stop();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _accept = false;
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    _enqueue(_camera.dispose);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Visibility(
    visible: _visible && _active,
    maintainState: true,
    child: MobileScanner(
      controller: _camera,
      onDetect: (frame) {
        if (mounted && _accept && _camera.value.isRunning) {
          widget.onDetect(frame);
        }
      },
      onDetectError: (error, stack) {
        if (mounted && _accept) widget.onDetectError?.call(error, stack);
      },
      errorBuilder: widget.errorBuilder,
      overlayBuilder: widget.overlayBuilder,
    ),
  );
}

/// Returns a candidate for a separate confirmation on the signed-in device.
class DeviceQrScanner extends StatefulWidget {
  const DeviceQrScanner({super.key});

  @override
  State<DeviceQrScanner> createState() => _DeviceQrScannerState();
}

class _DeviceQrScannerState extends State<DeviceQrScanner> {
  bool _done = false;
  String? _hint;

  bool get _canScan =>
      mounted && !_done && ModalRoute.of(context)?.isCurrent == true;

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
    return ColoredBox(
      color: Colors.black,
      child: VisibleQrCamera(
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
