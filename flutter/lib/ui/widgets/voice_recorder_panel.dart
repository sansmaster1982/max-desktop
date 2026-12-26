import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:record/record.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../state/dark_chat.dart';
import 'windows_voice.dart';

enum VoiceGesture { pressed, handsFree, release, cancel }

enum _Phase {
  permission,
  starting,
  recording,
  pausing,
  paused,
  resuming,
  stopping,
  ready,
  aborted,
}

/// Mounted by ChatInput only after an explicit microphone gesture. The
/// parent's chat/revision key disposes this panel when the destination changes.
class VoiceRecorderPanel extends StatefulWidget {
  const VoiceRecorderPanel({
    super.key,
    required this.protected,
    required this.gesture,
    required this.onDone,
    this.createRecorder = AudioRecorder.new,
  });

  final bool protected;
  final ValueListenable<VoiceGesture> gesture;
  final ValueChanged<VoiceInput?> onDone;
  final AudioRecorder Function() createRecorder;

  @override
  State<VoiceRecorderPanel> createState() => _VoiceRecorderPanelState();
}

class _VoiceRecorderPanelState extends State<VoiceRecorderPanel> {
  final _windows = defaultTargetPlatform == TargetPlatform.windows;
  final _audio = BytesBuilder(copy: false);
  final _levels = <double>[];
  AudioRecorder? _mic;
  StreamSubscription<Uint8List>? _chunks;
  StreamSubscription<RecordState>? _states;
  Future<void>? _closing;
  Timer? _timer;
  int _milliseconds = 0;
  bool _measuring = false;
  String? _error;
  _Phase _phase = _Phase.permission;
  late final AppLifecycleListener _lifecycle;
  ModalRoute<dynamic>? _route;

  bool get _available =>
      mounted &&
      _phase != _Phase.aborted &&
      _route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    widget.gesture.addListener(_handleGesture);
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        // System permission prompts can temporarily take focus.
        if (_phase != _Phase.permission) _abort();
      },
      onHide: _abort,
      onPause: _abort,
      onDetach: _abort,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A release/cancel can precede this recorder's first frame.
      if (widget.gesture.value == VoiceGesture.release ||
          widget.gesture.value == VoiceGesture.cancel) {
        _discard();
        return;
      }
      unawaited(_start());
    });
  }

  void _handleGesture() {
    if (!mounted) return;
    switch (widget.gesture.value) {
      case VoiceGesture.pressed:
      case VoiceGesture.handsFree:
        setState(() {});
      case VoiceGesture.cancel:
        _discard();
      case VoiceGesture.release:
        if (!_available || _milliseconds < 1000) {
          _discard();
        } else if (_phase == _Phase.recording || _phase == _Phase.ready) {
          unawaited(_stop(send: true));
        } else if (_phase != _Phase.stopping) {
          _discard();
        }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_route?.isCurrent != true) _abort();
  }

  Future<void> _release({bool keep = false}) => _closing ??= _shutDown(keep);

  Future<void> _shutDown(bool keep) async {
    _timer?.cancel();
    final mic = _mic;
    if (mic == null) return;
    try {
      if (keep) {
        await mic.stop();
      } else {
        await mic.cancel();
      }
    } finally {
      try {
        await mic.dispose();
      } finally {
        // stop() drains the stream. Don't gate sending on closing it twice.
        unawaited(_chunks?.cancel().catchError((_) {}));
        unawaited(_states?.cancel().catchError((_) {}));
      }
    }
  }

  void _abort([String? reason]) {
    if (!mounted || _phase == _Phase.aborted) return;
    setState(() {
      _phase = _Phase.aborted;
      _error = reason ?? uiText('Запись отменена.');
    });
    _audio.clear();
    unawaited(_release().catchError((_) {}));
  }

  void _discard() {
    _abort();
    widget.onDone(null);
  }

  @override
  void dispose() {
    _phase = _Phase.aborted;
    widget.gesture.removeListener(_handleGesture);
    _lifecycle.dispose();
    _audio.clear();
    unawaited(_release().catchError((_) {}));
    super.dispose();
  }

  Future<void> _start() async {
    if (!_available) return _abort();
    try {
      final mic = _mic = widget.createRecorder();
      if (!await mic.hasPermission()) {
        _abort(
          uiText("Нет доступа к микрофону. Проверьте разрешения приложения."),
        );
        return;
      }
      if (!_available) return _abort();
      setState(() => _phase = _Phase.starting);
      _states = mic.onStateChanged().listen((state) {
        if (_phase == _Phase.stopping || _phase == _Phase.ready) return;
        final unexpected = switch (state) {
          RecordState.stop => true,
          RecordState.pause =>
            _phase == _Phase.recording || _phase == _Phase.starting,
          RecordState.record => _phase == _Phase.paused,
        };
        if (unexpected) _abort(uiText("Запись прервана."));
      }, onError: (_) => _abort(uiText("Ошибка микрофона.")));
      final stream = await mic.startStream(
        RecordConfig(
          encoder: _windows ? AudioEncoder.pcm16bits : AudioEncoder.aacLc,
          sampleRate: 44100,
          bitRate: _windows ? 44100 * 16 : 64000,
          numChannels: 1,
        ),
      );
      if (!_available) return _abort();
      _chunks = stream.listen((bytes) {
        if (_phase == _Phase.aborted) return;
        final limit = _windows ? windowsPcmLimit : 8 * 1024 * 1024;
        if (_audio.length + bytes.length > limit) {
          _abort(uiText("Превышен размер записи."));
          return;
        }
        _audio.add(bytes);
      }, onError: (_) => _abort(uiText("Ошибка записи.")));
      _runTimer();
    } catch (_) {
      _abort(uiText("Не удалось начать запись."));
    }
  }

  // Never draw simulated sound. A device without metering still records.
  Future<void> _measure() async {
    if (_measuring) return;
    _measuring = true;
    try {
      final db = (await _mic!.getAmplitude()).current;
      if (_phase != _Phase.recording || !db.isFinite) return;
      if (_levels.length >= 100) _levels.removeAt(0);
      _levels.add(((db + 55) / 55).clamp(0.0, 1.0));
    } catch (_) {
      // Unsupported level reporting must not interrupt the audio stream.
    } finally {
      _measuring = false;
    }
  }

  void _runTimer() {
    setState(() => _phase = _Phase.recording);
    final elapsed = _milliseconds;
    _timer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!_available) return _abort();
      setState(
        () =>
            _milliseconds =
                (elapsed + timer.tick * 100).clamp(0, 300000).toInt(),
      );
      if (_milliseconds >= 300000) {
        unawaited(_stop(send: false));
      } else {
        unawaited(_measure());
      }
    });
  }

  Future<void> _togglePause() async {
    if (!_available) return _abort();
    try {
      if (_phase == _Phase.recording) {
        _timer?.cancel();
        setState(() => _phase = _Phase.pausing);
        await _mic!.pause();
        if (!_available) return _abort();
        setState(() => _phase = _Phase.paused);
      } else if (_phase == _Phase.paused) {
        setState(() => _phase = _Phase.resuming);
        await _mic!.resume();
        if (!_available) return _abort();
        _runTimer();
      }
    } catch (_) {
      _abort(uiText("Не удалось изменить состояние записи."));
    }
  }

  Future<void> _stop({required bool send}) async {
    if (!_available) return _abort();
    if (_phase == _Phase.recording || _phase == _Phase.paused) {
      setState(() => _phase = _Phase.stopping);
      try {
        await _release(keep: true);
        if (_windows && _available && _audio.isNotEmpty) {
          final encoded = await encodeWindowsVoice(_audio.takeBytes());
          if (!_available) {
            encoded.fillRange(0, encoded.length, 0);
            return _abort();
          }
          _audio.add(encoded);
        }
      } catch (_) {
        return _abort(uiText("Не удалось завершить запись."));
      }
      if (!_available) return _abort();
      if (_audio.isEmpty) return _abort(uiText("Не удалось записать звук."));
      setState(() => _phase = _Phase.ready);
    }
    if ((send || widget.gesture.value == VoiceGesture.release) &&
        _phase == _Phase.ready) {
      widget.onDone(
        VoiceInput(
          _audio.takeBytes(),
          protected: widget.protected,
          milliseconds: _milliseconds,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final holding = widget.gesture.value == VoiceGesture.pressed;
    final recording = _phase == _Phase.recording;
    final paused = _phase == _Phase.paused;
    final ready = _phase == _Phase.ready;
    final seconds = _milliseconds ~/ 1000;
    final duration =
        '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
    final status = switch (_phase) {
      _Phase.permission => uiText("Доступ к микрофону…"),
      _Phase.starting => uiText("Включение микрофона…"),
      _Phase.stopping => uiText("Остановка…"),
      _Phase.aborted => _error!,
      _ => null,
    };
    final label =
        ready
            ? uiText("Записано")
            : paused
            ? uiText("Пауза")
            : uiText("Идёт запись");
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && mounted) _discard();
      },
      child: Row(
        children: [
          IconButton(
            tooltip:
                _error == null ? uiText("Удалить запись") : uiText("Закрыть"),
            color: scheme.error,
            icon: Icon(
              _error == null ? Icons.delete_outline_rounded : Icons.close,
            ),
            onPressed: _discard,
          ),
          if (status != null)
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    color: _error == null ? scheme.onSurface : scheme.error,
                  ),
                ),
              ),
            )
          else ...[
            Expanded(
              child: Semantics(
                label: '$label, $duration',
                excludeSemantics: true,
                child: Container(
                  height: 42,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.09),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        ready
                            ? Icons.check_rounded
                            : paused
                            ? Icons.pause_rounded
                            : Icons.circle,
                        color: ready || paused ? scheme.primary : scheme.error,
                        size: ready || paused ? 16 : 12,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            duration,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: CustomPaint(
                          size: const Size(double.infinity, 28),
                          painter: _Waveform(List.of(_levels), scheme.primary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (holding) ...[
              const SizedBox(width: 6),
              SizedBox(
                width: 80,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    uiText("← Отмена"),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              CircleAvatar(
                backgroundColor: scheme.primary,
                foregroundColor: scheme.onPrimary,
                child: const Icon(Icons.mic_rounded),
              ),
            ] else ...[
              if (!ready)
                IconButton(
                  tooltip:
                      paused
                          ? uiText("Продолжить запись")
                          : uiText("Приостановить запись"),
                  color: scheme.primary,
                  icon: Icon(
                    paused ? Icons.mic_rounded : Icons.pause_rounded,
                    size: 28,
                  ),
                  onPressed: recording || paused ? _togglePause : null,
                ),
              IconButton.filled(
                tooltip:
                    widget.protected
                        ? uiText("Зашифровать и отправить")
                        : uiText("Отправить голосовое"),
                icon: Icon(
                  widget.protected
                      ? Icons.lock_rounded
                      : Icons.arrow_upward_rounded,
                ),
                onPressed:
                    (recording || paused || ready) && seconds >= 1
                        ? () => _stop(send: true)
                        : null,
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _Waveform extends CustomPainter {
  const _Waveform(this.levels, this.color);
  final List<double> levels;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen =
        Paint()
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round
          ..color = color;
    final mid = size.height / 2;
    for (int i = 0; i < size.width ~/ 4; i++) {
      final level = i < levels.length ? levels[levels.length - 1 - i] : 0.0;
      final height = level * (mid - 2);
      final x = size.width - 2 - 4 * i;
      canvas.drawLine(Offset(x, mid - height), Offset(x, mid + height), pen);
    }
  }

  @override
  bool shouldRepaint(_Waveform oldDelegate) => true;
}
