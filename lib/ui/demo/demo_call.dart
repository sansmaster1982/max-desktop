import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../l10n/strings.dart';

enum _Stage { permission, granted, starting, preview, recording, playing }

/// Android only. No call session, account or address book is involved.
class DemoCallScreen extends StatefulWidget {
  const DemoCallScreen({super.key});

  @override
  State<DemoCallScreen> createState() => _DemoCallScreenState();
}

class _DemoCallScreenState extends State<DemoCallScreen>
    with WidgetsBindingObserver {
  _Stage? _stage;
  bool _camera = false;
  String? _notice;
  ModalRoute<dynamic>? _route;
  MethodChannel? _channel;
  Timer? _limit;
  int _visit = 0;

  bool get _active =>
      mounted &&
      _route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  String get _failure =>
      _camera
          ? uiText(
            'Не удалось включить камеру. Закройте другие приложения, использующие камеру, и попробуйте ещё раз.',
          )
          : uiText(
            'Не удалось проверить звук. Закройте другие приложения, использующие микрофон, и попробуйте ещё раз.',
          );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_route?.isCurrent != true) _release();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_stage == null) return;
    // Android can grant a permission just before the prompt returns focus.
    if (state == AppLifecycleState.resumed) {
      if (_stage == _Stage.granted) _prepare();
      return;
    }
    if (state == AppLifecycleState.inactive &&
        (_stage == _Stage.permission || _stage == _Stage.granted)) {
      return;
    }
    _stop();
  }

  void _release() {
    ++_visit;
    _stage = null;
    _limit?.cancel();
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      channel.setMethodCallHandler(null);
      // PlatformView.dispose and the Android lifecycle also release the device.
      unawaited(channel.invokeMethod<void>('stop').catchError((_) {}));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _release();
    super.dispose();
  }

  void _stop([String? notice]) {
    _release();
    setState(() => _notice = notice);
  }

  Future<void> _request({required bool camera}) async {
    if (!_active || _stage != null) return;
    final visit = ++_visit;
    setState(() {
      _stage = _Stage.permission;
      _camera = camera;
      _notice = null;
    });
    try {
      final permission = camera ? Permission.camera : Permission.microphone;
      final result = await permission.request();
      if (visit != _visit) return;
      if (!result.isGranted) {
        _stop(
          camera
              ? uiText('Нет доступа к камере. Проверьте разрешения приложения.')
              : uiText(
                'Нет доступа к микрофону. Проверьте разрешения приложения.',
              ),
        );
        return;
      }
      _stage = _Stage.granted;
      if (_active) _prepare();
    } catch (_) {
      if (visit == _visit) _stop(_failure);
    }
  }

  void _prepare() {
    if (!_active) return _stop();
    setState(() => _stage = _Stage.starting);
    _limit = Timer(const Duration(seconds: 15), () => _stop(_failure));
  }

  Future<void> _start(int id, int visit) async {
    if (visit != _visit || !_active || _stage != _Stage.starting) return;
    final channel = _channel = MethodChannel('maxim/demo_call/$id');
    channel.setMethodCallHandler((call) async {
      if (visit != _visit || call.method != 'status') return;
      if (!_active) return _stop();
      switch (call.arguments) {
        case 'preview' when _camera:
          _limit?.cancel();
          _limit = Timer(const Duration(minutes: 1), _stop);
          setState(() => _stage = _Stage.preview);
        case 'recording' when !_camera:
          _limit?.cancel();
          _limit = Timer(const Duration(seconds: 20), () => _stop(_failure));
          setState(() => _stage = _Stage.recording);
        case 'playing' when !_camera:
          setState(() => _stage = _Stage.playing);
        case 'finished':
          _stop(
            _stage == _Stage.playing
                ? uiText(
                  'Вы слышали свой голос? Если нет, проверьте громкость.',
                )
                : null,
          );
        default:
          _stop(_failure);
      }
    });
    try {
      final ok = await channel.invokeMethod<bool>(
        'start',
        _camera ? 'camera' : 'microphone',
      );
      if (visit == _visit && ok != true) _stop(_failure);
    } catch (_) {
      if (visit == _visit) _stop(_failure);
    }
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final theme = Theme.of(context);
    final visit = _visit;
    final stage = _stage;
    return Scaffold(
      key: const Key('demoCallScreen'),
      appBar: AppBar(
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(uiText('Проверка звонка')),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (stage == null) ...[
                    if (_notice != null) ...[
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _notice!,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text(
                      uiText(
                        'Проверка проходит на устройстве. Никто не получит звонок, звук или видео.',
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      uiText(
                        'Скажите несколько слов. Вы услышите запись через 5 секунд, затем она удалится.',
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      key: const Key('demoTestMicrophone'),
                      onPressed: () => _request(camera: false),
                      icon: const Icon(Icons.mic_outlined),
                      label: Text(
                        uiText('Проверить микрофон'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const Divider(height: 32),
                    Text(
                      uiText(
                        'Посмотрите, как вы будете выглядеть во время звонка. Видео не записывается.',
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      key: const Key('demoTestCamera'),
                      onPressed: () => _request(camera: true),
                      icon: const Icon(Icons.videocam_outlined),
                      label: Text(
                        uiText('Проверить камеру'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ] else ...[
                    if (stage != _Stage.permission && stage != _Stage.granted)
                      SizedBox(
                        height:
                            _camera
                                ? MediaQuery.sizeOf(context).height * .45
                                : 100,
                        child: AndroidView(
                          key: ValueKey(visit),
                          viewType: 'maxim/demo_call',
                          onPlatformViewCreated: (id) => _start(id, visit),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        switch (stage) {
                          _Stage.preview => uiText(
                            'Камера включена. Предпросмотр остановится через минуту.',
                          ),
                          _Stage.playing => uiText('Воспроизведение записи'),
                          _Stage.recording => uiText(
                            'Идёт запись. Говорите в течение 5 секунд.',
                          ),
                          _ => uiText('Подготовка проверки…'),
                        },
                        style: theme.textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const Key('demoTestStop'),
                      onPressed: _stop,
                      icon: const Icon(Icons.stop_rounded),
                      label: Text(
                        uiText('Остановить проверку'),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
