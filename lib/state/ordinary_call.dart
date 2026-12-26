import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:maxim_messenger/l10n/strings.dart';

import '../core/errors.dart';
import '../data/max/lz4_block.dart';
import '../data/max/max_client.dart';
import 'ios_call_page.dart';
import 'windows_call_host.dart';

// Public identifier of the pinned web calls SDK, shared with desktop MAXIM.
const _appKey = 'CNHIJPLGDIHBABABA';
const _channel = MethodChannel('maxim/ordinary_call');
String get _changed => uiText("Соединение MAX изменилось. Звонок остановлен.");
String get _failed =>
    uiText("Не удалось выполнить запрос звонка. Повторите вручную.");
String get _closed => uiText("Звонок завершён.");
String get _offline =>
    uiText("Нет соединения с MAX. Дождитесь подключения и повторите звонок.");
String get _noSettings =>
    uiText("MAX не подтвердил настройки звонков для этой сессии.");
String get _noTicket =>
    uiText("Не удалось получить разрешение на звонки от MAX. (ЗВ-1)");
String get _accessTimeout =>
    uiText("Сервис звонков не ответил вовремя. Проверьте соединение. (ЗВ-2)");
String get _accessSdk =>
    uiText("Модуль звонков не смог завершить авторизацию. (ЗВ-6)");
String get _unavailable =>
    uiText("MAX не смог вызвать этого собеседника. (ЗВ-10)");
String get _badStart =>
    uiText("MAX не передал параметры соединения для вызова. (ЗВ-11)");
String get _startTimeout => uiText(
  "MAX не подтвердил начало вызова вовремя. Проверьте журнал звонков. (ЗВ-12)",
);
String get _startFailed =>
    uiText("Не удалось подтвердить начало вызова в MAX. (ЗВ-13)");
String get _setupFailed =>
    uiText("Модуль звонков не смог начать вызов. (ЗВ-14)");
String get _connectFailed =>
    uiText("Вызов начат, но соединиться не удалось. (ЗВ-15)");
bool _inUse = false;

enum _Mode { module, access, outgoing, incoming, decline }

enum IncomingCallAction { audio, video, decline }

bool get ordinaryCallBusy => _inUse;

Future<String> respondToIncomingCall({
  required MaxClient client,
  required IncomingCallNotice notice,
  required IncomingCallAction action,
  required String title,
}) => _run(
  client: client,
  mode: action == IncomingCallAction.decline ? _Mode.decline : _Mode.incoming,
  video: action == IncomingCallAction.video,
  title: title,
  notice: notice,
);

// 137 carries a size-prefixed LZ4 block. Inspect only transport origins,
// never the opaque TURN credentials, and never trust a renderer-provided URL.
List<String> _incomingOrigins(String vcp) {
  final colon = vcp.indexOf(':');
  if (colon <= 0 || colon > 7) throw const FormatException();
  final prefix = vcp.substring(0, colon);
  if (!RegExp(r'^[0-9]+$').hasMatch(prefix)) throw const FormatException();
  final size = int.parse(prefix);
  if (size < 1 || size > 1048576) throw const FormatException();
  final encoded = vcp.substring(colon + 1);
  if (!RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(encoded)) {
    throw const FormatException();
  }
  final decoded = Lz4Block.decompress(base64.decode(encoded), size);
  final record = jsonDecode(utf8.decode(decoded));
  if (record is! Map) throw const FormatException();
  return [
    WindowsCallHost.origin(_text(record['wse'], 8192)),
    if (record['wte'] != null && record['wte'] != '')
      WindowsCallHost.origin(_text(record['wte'], 8192)),
  ];
}

/// Explicitly check the user's own session. This operation has no callee,
/// camera, call-history callback or permission to start a conversation.
Future<String> checkCallAccess(MaxClient client) => _run(
  client: client,
  mode: _Mode.access,
  title: uiText("Проверка доступа к звонкам"),
  video: false,
);

Future<String> runOrdinaryCall({
  required MaxClient client,
  required bool check,
  required bool video,
  required String title,
  int? peerUserId,
  void Function()? onStarted,
}) => _run(
  client: client,
  mode: check ? _Mode.module : _Mode.outgoing,
  title: check ? uiText("Проверка модуля звонков") : title.trim(),
  video: !check && video,
  peerUserId: check ? null : peerUserId,
  onStarted: check ? null : onStarted,
);

Future<String> _run({
  required MaxClient client,
  required _Mode mode,
  required bool video,
  required String title,
  int? peerUserId,
  void Function()? onStarted,
  IncomingCallNotice? notice,
}) async {
  if (_inUse) return uiText("Окно звонка уже открыто.");
  _inUse = true;
  try {
    if (mode == _Mode.outgoing &&
        (peerUserId == null ||
            peerUserId <= 0 ||
            client.myProfileId == null ||
            peerUserId == client.myProfileId)) {
      return uiText("Выберите собеседника для личного звонка.");
    }
    final session = mode == _Mode.module ? null : client.callSession;
    if (mode != _Mode.module && session == null) {
      return _offline;
    }
    if (notice != null &&
        (!notice.isCurrentFor(client) || video && !notice.video)) {
      return _changed;
    }
    final call = _Call(
      client,
      mode,
      session,
      peerUserId,
      video,
      title,
      onStarted,
      notice,
    );
    if (notice != null) {
      try {
        final offer = notice.claimFor(client);
        call._incomingOrigins = _incomingOrigins(offer.vcp);
        call._conversation = offer.conversationId;
        call._incomingVcp = offer.vcp;
      } catch (_) {
        return uiText("Не удалось подтвердить параметры входящего звонка.");
      }
    }
    return await call.run();
  } catch (_) {
    return _failed;
  } finally {
    _inUse = false;
  }
}

String _text(Object? value, [int max = 262144]) {
  if (value is! String || value.trim().isEmpty || value.length > max) {
    throw const FormatException();
  }
  return value;
}

void _endpoint(Object? raw, {bool signaling = false}) {
  final address = _text(raw, 8192);
  final url = Uri.parse(address);
  if (RegExp(r'[\x00-\x20\\@]').hasMatch(address.split('?').first) ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      url.hasFragment ||
      (!signaling && url.hasQuery) ||
      !(url.scheme == 'https' || (signaling && url.scheme == 'wss'))) {
    throw const FormatException();
  }
}

Map<String, Object?> _config(Map<String, dynamic>? raw) {
  final server = raw?['server'];
  final experiments =
      raw != null && raw.containsKey('experiments')
          ? raw['experiments']
          : const {};
  const flag = 'p2p-calls-enabled';
  if (server is! Map ||
      experiments is! Map ||
      (server.containsKey(flag) && server[flag] != true) ||
      (experiments[flag] != null && experiments[flag] != true)) {
    throw const FormatException();
  }
  _endpoint(server['calls-endpoint']);
  final domain = server['calls-test-domain'] ?? '';
  if (domain is! String ||
      domain.length > 253 ||
      (domain.isNotEmpty && !RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(domain))) {
    throw const FormatException();
  }
  return {
    'appVersion': '26.10.11',
    'apiBaseUrl': server['calls-endpoint'],
    'apiKey': _appKey,
    'domain': domain.isEmpty ? null : domain,
    'fastHangup': server['calls-fast-hangup'] == true,
  };
}

/// Only examines the configuration already received on login. Does not ask
/// the SDK for a call token or contact any recipient.
String callReadiness(MaxClient client) {
  if (client.callSession == null) {
    return _offline;
  }
  try {
    _config(client.callConfig);
    return uiText("Настройки звонков получены от MAX.");
  } on FormatException {
    return _noSettings;
  }
}

class _Call {
  _Call(
    this.client,
    this.mode,
    this.session,
    this.peer,
    this.video,
    this.title,
    this.onStarted,
    this.notice,
  );
  final MaxClient client;
  final _Mode mode;
  final Object? session;
  final int? peer;
  final bool video;
  final String title;
  final void Function()? onStarted;
  bool get check => mode == _Mode.module;
  bool get access => mode == _Mode.access;
  final IncomingCallNotice? notice;
  List<String> _incomingOrigins = const [];
  String? _incomingVcp;
  bool get declining => mode == _Mode.decline;
  bool get current =>
      check ||
      (identical(client.callSession, session) &&
          (notice == null || notice!.isCurrentFor(client)));
  final _done = Completer<String>();
  final _destroyed = Completer<void>();
  WindowsCallHost? _windows;
  Timer? _deadline;
  Timer? _monitor;
  Map<String, Object?>? _settings;
  String? _conversation;
  bool _ready = false;
  bool _started = false;
  bool _connected = false;
  bool _cancelling = false;
  bool _hungUp = false;
  bool _declineConfirmed = false;
  bool _authorized = false;
  int _tokenRequests = 0;
  final _requests = <String>{};
  String _stage = 'stage_startup';

  // An outgoing request or ringing event does not confirm a conversation.
  String get _outcome {
    if (check || access) return uiText("Проверка отменена.");
    if (_connected) return _closed;
    if (_cancelling) return uiText("Вызов отменён до соединения.");
    return uiText("Соединение не установлено.");
  }

  void _end(String status) {
    if (!_done.isCompleted) _done.complete(status);
  }

  void _limit(int seconds, String message) {
    _deadline?.cancel();
    _deadline = Timer(Duration(seconds: seconds), () => _end(message));
  }

  Future<String> run() async {
    if (Platform.isIOS) {
      try {
        if (await _channel.invokeMethod<bool>('isSupported') != true) {
          return uiText("Для звонков нужна iOS 15 или новее.");
        }
      } catch (_) {
        return uiText("Не удалось проверить поддержку звонков на iPhone.");
      }
    }
    if (!check) {
      try {
        await client
            .ensureCallConfig(session!)
            .timeout(const Duration(seconds: 15));
        if (!current) return _changed;
        _settings = _config(client.callConfig);
      } catch (_) {
        return !current ? _changed : _noSettings;
      }
    }
    var opening = false;
    IosCallPage? page;
    AppLifecycleListener? lifecycle;
    if (Platform.isWindows && defaultTargetPlatform == TargetPlatform.windows) {
      _windows = WindowsCallHost(
        check: check,
        access: access,
        video: video,
        mayCapture:
            () =>
                !declining &&
                current &&
                _ready &&
                !_done.isCompleted &&
                !_cancelling,
        receive: _receive,
        failed:
            (code) => _end(
              code == 'runtime'
                  ? uiText(
                    "Для звонков установите Microsoft Edge WebView2 Runtime.",
                  )
                  : uiText(
                    "Окно звонка закрылось. Завершение звонка не подтверждено.",
                  ),
            ),
      );
    } else {
      _channel.setMethodCallHandler(_receive);
    }
    try {
      if (Platform.isIOS) {
        try {
          page = await IosCallPage.open(
            check: check,
            video: video,
            endpoint: access ? _settings!['apiBaseUrl'] as String : null,
          );
        } catch (_) {
          return uiText("Не удалось загрузить модуль звонков.");
        }
        if (!current) return _changed;
      }
      if (_windows != null) {
        try {
          lifecycle = AppLifecycleListener(
            onExitRequested: () async {
              _end(_outcome);
              await _windows!.close();
              return AppExitResponse.exit;
            },
          );
          await _windows!.open(uiLanguage);
        } on ProcessException catch (error) {
          return error.errorCode == 5
              ? uiText("Windows запретила запуск MAXIM.CallHost.exe.")
              : uiText("Не удалось запустить модуль звонков.");
        } on FileSystemException {
          return uiText(
            "Проверьте папку call_host рядом с MAXIM и доступ к временным файлам.",
          );
        } catch (_) {
          return uiText("Не удалось загрузить модуль звонков.");
        }
        if (!current) return _changed;
      }
      if (!check) {
        _monitor = Timer.periodic(const Duration(milliseconds: 350), (_) {
          if (!current) _end(_changed);
        });
      }
      // Android reports stage_assets after its own 45 s startup timeout.
      if (!_ready) _limit(47, uiText("Модуль звонков не ответил."));
      if (_windows == null) {
        opening = true;
        final opened = await _channel
            .invokeMethod<bool>('open', {
              if (page != null) 'pageUrl': page.pageUrl,
              if (uiLanguage != 'ru') 'uiLanguage': uiLanguage,
              'check': check,
              if (access) ...{
                'accessCheck': true,
                'apiBaseUrl': _settings!['apiBaseUrl'],
              },
              'video': video,
              'title': title.length > 256 ? uiText("Звонок MAX") : title,
            })
            .timeout(const Duration(seconds: 12));
        opening = opened == true;
        if (!opening) return uiText("Не удалось открыть модуль звонков.");
      }
      final outcome = await _done.future;
      final label = MaxClient.callSessionLabel(session);
      if (label != null && (access || outcome.contains('(ЗВ-'))) {
        return '$outcome · $label';
      }
      return outcome;
    } catch (_) {
      return uiText("Не удалось запустить модуль звонков.");
    } finally {
      _end(_closed);
      _deadline?.cancel();
      _monitor?.cancel();
      try {
        if (opening && !_destroyed.isCompleted) {
          await _channel
              .invokeMethod<void>('close')
              .timeout(const Duration(seconds: 2));
          await _destroyed.future.timeout(const Duration(seconds: 2));
        }
      } catch (_) {
        // Closing the native activity may detach the messenger.
      } finally {
        if (_windows == null) {
          _channel.setMethodCallHandler(null);
        } else {
          lifecycle?.dispose();
          await _windows!.close();
        }
        await page?.close();
      }
    }
  }

  Future<void> _post(Map<String, Object?> data) async {
    if (_done.isCompleted) return;
    if (!current) return _end(_changed);
    if (_windows != null) {
      _windows!.post(data);
      return;
    }
    final accepted = await _channel
        .invokeMethod<bool>('post', jsonEncode(data))
        .timeout(const Duration(seconds: 5));
    if (accepted != true) _end(_failed);
  }

  Future<void> _receive(MethodCall call) async {
    if (call.method == 'closed') {
      if (!_destroyed.isCompleted) _destroyed.complete();
      _end(_outcome);
      return;
    }
    if (_done.isCompleted || call.method != 'message') return;
    try {
      if (!current) return _end(_changed);
      final msg = jsonDecode(_text(call.arguments, 630000)) as Map;
      switch (msg['type']) {
        case 'report':
          final name = _text(msg['name'], 64);
          if (name == 'ready' && !_ready && !_cancelling) {
            _ready = true;
            if (!check) {
              _windows?.allowOrigins([
                _settings!['apiBaseUrl'] as String,
                ..._incomingOrigins,
              ]);
            }
            if (check) {
              await _post({'type': 'check'});
            } else if (access) {
              _limit(40, _accessTimeout);
              await _post({
                'type': 'command',
                'method': 'checkAccess',
                'args': [_settings],
              });
            } else {
              _limit(120, uiText("Нет ответа на звонок."));
              await _post({
                'type': 'command',
                'method': 'launch',
                'args': [
                  {
                    'generation': 1,
                    if (notice != null) ...{
                      'mode': 'incoming',
                      'conversationId': _conversation,
                      'vcp': _incomingVcp,
                      'accept': !declining,
                    } else ...{
                      'mode': 'outgoing',
                      'contactId': peer.toString(),
                    },
                    'isVideo': video,
                    'title': title.length > 256 ? uiText("Звонок MAX") : title,
                  },
                  _settings,
                ],
              });
            }
          } else if (name == 'access_ready' && access) {
            if (!_authorized || _cancelling || !_ready) return _end(_accessSdk);
            // A remote disable or reconnect while the SDK is working wins.
            try {
              final settings = _config(client.callConfig);
              if (settings['apiBaseUrl'] != _settings?['apiBaseUrl'] ||
                  settings['domain'] != _settings?['domain']) {
                return _end(_noSettings);
              }
            } on FormatException {
              return _end(_noSettings);
            }
            _end(uiText("Доступ к звонкам подтверждён. Можно звонить."));
          } else if (name == 'cancel' && !_cancelling) {
            _cancelling = true;
            if (access) return _end(_outcome);
            _limit(
              6,
              uiText("Звонок закрыт. Подтверждение отбоя не получено."),
            );
          } else if (name == 'ended') {
            _end(
              declining && _authorized && (_declineConfirmed || !_cancelling)
                  ? uiText("Вызов отклонён.")
                  : _outcome,
            );
          } else if (name == 'active' && !check && !_cancelling && _started) {
            _connected = true;
            _deadline?.cancel();
          } else if (name.startsWith('stage_')) {
            _stage = name;
          } else if (name == 'error') {
            _end(switch (_stage) {
              'stage_permissions' =>
                video
                    ? uiText("Разрешите MAXIM доступ к микрофону и камере.")
                    : uiText("Разрешите MAXIM доступ к микрофону."),
              'stage_media' =>
                video
                    ? uiText("Не удалось включить звук или видео.")
                    : uiText("Не удалось включить звук."),
              'stage_token' => _noTicket,
              'stage_auth_timeout' => _accessTimeout,
              'stage_auth_network' => uiText(
                "Не удалось подключиться к сервису звонков. Попробуйте другую сеть. (ЗВ-3)",
              ),
              'stage_auth_denied' => uiText(
                "Сервис звонков отклонил авторизацию в этой сессии. (ЗВ-4)",
              ),
              'stage_auth_server' => uiText(
                "Сервис звонков вернул ошибку. Попробуйте позже. (ЗВ-5)",
              ),
              'stage_authorize' || 'stage_auth_sdk' => _accessSdk,
              'stage_auth_limit' => uiText(
                "Слишком много запросов к сервису звонков. Подождите перед повтором. (ЗВ-7)",
              ),
              'stage_assets' => uiText("Не удалось загрузить модуль звонков."),
              'stage_call' when _connected => uiText("Связь прервалась."),
              'stage_call' => _started ? _connectFailed : _setupFailed,
              _ => uiText("Ошибка запуска модуля звонков."),
            });
          }
        case 'checked':
          if (check && _ready && !_cancelling) {
            _end(
              msg['ok'] == true
                  ? uiText("Модуль звонков готов.")
                  : uiText("Модуль звонков не прошёл проверку."),
            );
          }
        case 'rpc':
          if (check ||
              !_ready ||
              msg['generation'] != 1 ||
              msg['generation'] is! int) {
            throw const FormatException();
          }
          await _rpc(msg);
      }
    } catch (_) {
      _end(_failed);
    }
  }

  Future<void> _rpc(Map message) async {
    final id = _text(message['id'], 80);
    if (_requests.length >= 128 || !_requests.add(id)) {
      throw const FormatException();
    }
    final op = _text(message['op'], 32);
    if (access && op != 'call_token') return _end(_accessSdk);
    final payload = jsonDecode(_text(message['payload'], 300000)) as Map;
    if (_hungUp || (_cancelling && op != 'fast_hangup')) return;
    final int opcode;
    final Map<String, Object?>? wire;
    switch (op) {
      case 'call_token':
        if (payload.isNotEmpty || ++_tokenRequests > (access ? 1 : 2)) {
          throw const FormatException();
        }
        opcode = 158;
        wire = null;
      case 'fast_start':
        if (mode != _Mode.outgoing ||
            !_authorized ||
            _conversation != null ||
            payload.length != 3 ||
            payload['isVideo'] != video) {
          throw const FormatException();
        }
        _conversation = _text(payload['conversationId'], 256);
        opcode = 78;
        wire = {
          'conversationId': _conversation,
          'internalParams': _text(payload['internalParams']),
          'isVideo': video,
          'calleeIds': [peer!],
        };
      case 'fast_hangup':
        if (!_authorized ||
            _conversation == null ||
            _settings?['fastHangup'] != true ||
            payload['conversationId'] != _conversation ||
            !payload.keys.every(
              const {'conversationId', 'reason', 'internalParams'}.contains,
            )) {
          throw const FormatException();
        }
        _hungUp = true;
        _cancelling = true;
        _limit(6, uiText("Звонок закрыт. Подтверждение отбоя не получено."));
        opcode = 167;
        wire = {
          'conversationId': _conversation,
          'reason': _text(payload['reason'], 256),
          if (payload.containsKey('internalParams'))
            'internalParams': _text(payload['internalParams']),
        };
      default:
        throw const FormatException();
    }
    final Map<String, Object?> response;
    try {
      final result = await client
          .callRpc(session!, opcode, wire)
          .timeout(const Duration(seconds: 20));
      if (_done.isCompleted || (_cancelling && opcode != 167)) return;
      if (!current) return _end(_changed);
      response = _response(opcode, result);
    } catch (error) {
      if (!current) return _end(_changed);
      if (_cancelling && opcode != 167) return;
      if (opcode == 78) {
        // The request may have reached the callee. Never redial automatically.
        return _end(switch (error) {
          MaxTimeout() || TimeoutException() => _startTimeout,
          MaxNotConnected() => _offline,
          FormatException() => _badStart,
          _ => _startFailed,
        });
      }
      if (opcode != 158) rethrow;
      _end(switch (error) {
        MaxTimeout() || TimeoutException() => _accessTimeout,
        CallTicketRejected() => uiText(
          "MAX отклонил запрос разрешения на звонки. (ЗВ-9)",
        ),
        MaxNotConnected() => _offline,
        FormatException() => uiText(
          "Не удалось прочитать ответ MAX для звонков. (ЗВ-8)",
        ),
        _ => _noTicket,
      });
      return;
    }
    if (opcode == 158) {
      _authorized = true;
      if (mode == _Mode.incoming) _started = true;
    }
    if (opcode == 167 && declining && response['success'] == true) {
      _declineConfirmed = true;
    }
    if (opcode == 78) {
      if ((response['rejectedParticipants'] as List).isNotEmpty) {
        return _end(_unavailable);
      }
      // A rejection can also come as an empty list without caller params.
      // Neither case should enter history or appear as an answered call.
      if (response['internalCallerParams'] == null) return _end(_badStart);
      if (_windows != null) {
        final record =
            jsonDecode(response['internalCallerParams'] as String) as Map;
        _windows!.allowOrigins([
          record['endpoint'] as String,
          if (record['wtEndpoint'] != null && record['wtEndpoint'] != '')
            record['wtEndpoint'] as String,
        ]);
      }
      _started = true;
      onStarted?.call();
    }
    await _post({
      'type': 'reply',
      'id': id,
      'raw': jsonEncode({'ok': true, 'result': response}),
    });
  }

  Map<String, Object?> _response(int opcode, Map<String, dynamic> data) {
    if (opcode == 158) {
      final lifetime = data['token_lifetime_ts'];
      final refresh = data['token_refresh_ts'];
      if (lifetime is! num ||
          !lifetime.isFinite ||
          refresh is! num ||
          !refresh.isFinite) {
        throw const FormatException();
      }
      return {
        'token': _text(data['token'], 32768),
        'lifetimeTs': lifetime,
        'refreshTs': refresh,
      };
    }
    if (opcode == 167) {
      if (data['success'] is! bool) throw const FormatException();
      return {'success': data['success']};
    }
    final rejected = data['rejectedParticipants'];
    if (rejected is! List) throw const FormatException();
    final normalized = <Map<String, String>>[];
    for (final p in rejected) {
      if (p is! Map || p['id'].toString() != peer.toString()) {
        throw const FormatException();
      }
      normalized.add({
        'id': peer.toString(),
        'status': _text(p['errorCode'], 256),
      });
    }
    final params = data['internalCallerParams'];
    if (params != null) {
      final record = jsonDecode(_text(params));
      if (record is! Map) throw const FormatException();
      _endpoint(record['endpoint'], signaling: true);
      if (record['wtEndpoint'] != null && record['wtEndpoint'] != '') {
        _endpoint(record['wtEndpoint'], signaling: true);
      }
    }
    return {'internalCallerParams': params, 'rejectedParticipants': normalized};
  }
}
