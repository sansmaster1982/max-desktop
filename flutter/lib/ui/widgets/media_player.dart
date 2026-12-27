import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../core/android_attachment_actions.dart';
import '../../core/attachment_name.dart';
import '../../core/attachment_uri.dart';
import '../../core/dark_message.dart';
import '../../core/errors.dart';
import '../../core/local_playback.dart';
import '../../core/outgoing_files.dart';
import '../../core/private_media.dart';
import '../../core/voice_container.dart';
import '../../data/max/models/attach.dart';
import '../../data/max/models/upload_input.dart';
import '../../state/chats_controller.dart';
import '../../state/dark_chat.dart' show DarkChatError;
import '../../state/providers.dart';
import 'account_image.dart';
import 'attachment_save.dart';

part 'message_media_save.dart';
part 'message_media_share.dart';

typedef AttachmentContextMenu =
    void Function(MaxAttach file, Offset anchor, VoidCallback open);

/// Windows media_kit probes file contents, including playlists, independent
/// of the suffix. Only offer recognized binary containers to the player.
String? windowsMediaSuffix(List<int> bytes, {required bool audio}) {
  if (bytes.length < 12) return null;
  final prefix = String.fromCharCodes(bytes.take(12));
  if (prefix.startsWith('OggS')) return '.ogg';
  if (prefix.startsWith('fLaC')) return '.flac';
  if (prefix.startsWith('ID3')) return '.mp3';
  if (prefix.startsWith('RIFF') && prefix.endsWith('WAVE')) return '.wav';
  if (prefix.startsWith('RIFF') && prefix.endsWith('AVI ')) return '.avi';
  if (prefix.startsWith('ftyp', 4) ||
      prefix.startsWith('moov', 4) ||
      prefix.startsWith('mdat', 4)) {
    return audio ? '.m4a' : '.mp4';
  }
  if (prefix.startsWith('\x1a\x45\xdf\xa3')) return '.webm';
  if (bytes[0] == 0xff && (bytes[1] & 0xf6) == 0xf0) return '.aac';
  if (bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0) return '.mp3';
  return null;
}

bool _darkName(String? name) =>
    name?.trimRight().toLowerCase().endsWith('.darkm') == true;

bool isEncryptedMedia(MaxAttach a) =>
    _darkName(a.fileName) ||
    _darkName(a.localPath) ||
    _darkName(Uri.tryParse(a.downloadUrl ?? '')?.path);

typedef RevealedFile = ({String name, Uint8List data});

/// Only after authenticated decryption. A name alone must never turn a text
/// playlist, a disguised video or a second encrypted envelope into audio.
String? privateVoiceSuffix(RevealedFile file) {
  final suffix = windowsMediaSuffix(file.data, audio: true);
  final extension = p.extension(file.name).toLowerCase();
  const formats = {'.aac', '.m4a', '.mp3', '.wav', '.ogg', '.opus', '.flac'};
  if (!formats.contains(suffix) || !formats.contains(extension)) return null;
  return suffix;
}

/// Never pass an arbitrary attachment URL to a player or an external app.
Uri? trustedMediaUri(Object? value) {
  final uri = trustedAttachmentUri(value);
  return uri != null && !_darkName(uri.path) ? uri : null;
}

Uri? mediaPlaybackUri(Map<String, dynamic> result) {
  // VIDEO_PLAY uses one field per resolution. Manifests could refer to
  // arbitrary segment hosts, so only hand a complete file to the native player.
  for (final field in const [
    'MP4_1080',
    'MP4_720',
    'MP4_480',
    'MP4_360',
    'MP4_240',
    'MP4_144',
    'url',
    'videoUrl',
    'audioUrl',
    'downloadUrl',
    'baseUrl',
  ]) {
    final uri = trustedMediaUri(result[field]);
    if (uri != null && !_playlist(uri.path)) return uri;
  }
  return null;
}

bool _playlist(String path) => const {
  '.m3u',
  '.m3u8',
  '.mpd',
  '.ism',
  '.pls',
}.contains(p.extension(path).toLowerCase());

_MediaError get _unavailable =>
    _MediaError(uiText("Запись недоступна. Ссылка могла устареть."));
_MediaError get _noLink => _MediaError(
  uiText(
    "MAX не предоставил прямую ссылку на запись. Попробуйте открыть её позже из чата.",
  ),
);

/// Network failures and platform errors may contain signed URLs, local paths
/// and server-supplied text. Only display client-owned messages.
enum PlaybackStage {
  file(
    'Не удалось открыть файл записи. Проверьте свободное место на устройстве.',
  ),
  link('Не удалось получить ссылку на запись от MAX. Откройте чат заново.'),
  download('Не удалось скачать запись. Проверьте подключение к интернету.'),
  decode(
    'Плеер не смог прочитать запись. Файл повреждён или формат не поддерживается.',
  ),
  play('Плеер не смог воспроизвести запись. Попробуйте ещё раз.');

  const PlaybackStage(this._description);
  final String _description;
  String get description => uiText(_description);

  String describe(Object error) => switch (error) {
    _MediaError() => error.message,
    MaxRejected() => uiText("MAX отклонил запрос на доступ к записи."),
    MaxNotConnected() ||
    MaxTimeout() => uiText("Нет связи с MAX. Попробуйте открыть запись позже."),
    FileSystemException() => PlaybackStage.file.description,
    _ => description,
  };
}

/// Never pass signed URLs to a native player. Revalidate each redirect, and
/// refresh a stale cached link once. A failed fresh link is final.
Future<http.StreamedResponse> openPlaybackStream(
  MaxAttach attach, {
  required http.Client httpClient,
  required Future<Map<String, dynamic>> Function() refresh,
  required bool Function() current,
}) async {
  if (isEncryptedMedia(attach) || !current()) throw _noLink;
  final direct = mediaPlaybackUri({'url': attach.downloadUrl});
  for (var attempt = direct == null ? 1 : 0; attempt <= 1; attempt++) {
    if (!current()) throw _unavailable;
    if (attempt == 1 && attach.fileId == null) throw _noLink;
    final link = attempt == 0 ? direct : mediaPlaybackUri(await refresh());
    if (link == null) throw _noLink;
    var uri = link;
    for (var hop = 0; hop < 5; hop++) {
      if (!current()) throw _unavailable;
      final request = http.Request('GET', uri)..followRedirects = false;
      final response = await httpClient
          .send(request)
          .timeout(const Duration(seconds: 30));
      final status = response.statusCode;
      if (current() && status == 200) return response;
      await response.stream.listen(null).cancel();
      if (!current()) throw _unavailable;
      if (const {401, 403, 404, 410}.contains(status)) {
        if (attempt == 0 && attach.fileId != null) break;
        if (status == 401 || status == 403) {
          throw _MediaError(uiText("MAX не разрешил скачать запись."));
        }
        throw _MediaError(uiText("Запись больше недоступна на сервере MAX."));
      }
      if (status >= 400) {
        throw _MediaError(
          uiText("Сервер не смог передать запись. Повторите позже."),
        );
      }
      if (!const {301, 302, 303, 307, 308}.contains(status) || hop == 4) {
        throw _unavailable;
      }
      final next = response.headers['location'];
      if (next == null) throw _unavailable;
      final target = trustedMediaUri(uri.resolve(next).toString());
      if (target == null || _playlist(target.path)) throw _unavailable;
      uri = target;
    }
  }
  throw _unavailable;
}

/// Compare both the original and canonical locations to reject symlinks
/// escaping the application's media directory.
Future<File?> localMediaFile(String path, Directory root) async {
  if (!p.isAbsolute(path) ||
      !p.isWithin(root.path, path) ||
      _darkName(path) ||
      _playlist(path)) {
    return null;
  }
  try {
    final canonicalRoot = await root.resolveSymbolicLinks();
    final canonical = await File(path).resolveSymbolicLinks();
    if (!p.isWithin(canonicalRoot, canonical) ||
        _darkName(canonical) ||
        _playlist(canonical)) {
      return null;
    }
    final file = File(canonical);
    return await file.exists() ? file : null;
  } on FileSystemException {
    return null;
  }
}

// A token belongs to one mounted bubble, never to a URL or file ID. Rebuilding
// a recycled row must not start playback, even for the same forwarded file.
final _activeVoice = StateProvider.autoDispose<Object?>((ref) => null);

// The Windows runner can report no lifecycle state before its first focus
// transition. An explicit tap on the current route is valid in that case.
// Never treat a reported inactive, hidden or paused state as foreground.
bool _canStartPlayback(BuildContext context) {
  final state = WidgetsBinding.instance.lifecycleState;
  final active =
      state == AppLifecycleState.resumed ||
      (state == null && defaultTargetPlatform == TargetPlatform.windows);
  // The current route may still be mounted behind the app lock.
  return active &&
      TickerMode.of(context) &&
      ModalRoute.isCurrentOf(context) == true;
}

final voicePlaybackProvider = Provider<LocalPlayback Function(File)>(
  (ref) =>
      Platform.isWindows ? LocalPlayback.windowsAudio : LocalPlayback.standard,
);

class _VoiceRequests {
  Object? pending;
}

final _voiceRequests = Provider((ref) => _VoiceRequests());

/// Opening a .darkm can involve a download and password prompt. Only that
/// explicit gesture may start the revealed audio, once, unless superseded.
bool Function() requestVoiceAfterOpen(WidgetRef ref) {
  final requests = ref.read(_voiceRequests);
  final token = requests.pending = Object();
  return () {
    if (requests.pending != token) return false;
    requests.pending = null;
    return true;
  };
}

void stopChatAudio(WidgetRef ref) {
  ref.read(_voiceRequests).pending = null;
  ref.read(_activeVoice.notifier).state = null;
}

void _encryptedNotice(BuildContext context) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        uiText("Откройте зашифрованное вложение через Dark Message."),
      ),
    ),
  );
}

class InlineVoicePlayer extends ConsumerStatefulWidget {
  const InlineVoicePlayer({
    super.key,
    required this.attach,
    required this.chatId,
    required this.messageId,
    this.privateVoice,
    this.consumeOpenRequest,
    this.startOnOpen = false,
  });
  final MaxAttach attach;
  final int chatId;
  final int? messageId;
  final Future<RevealedFile> Function()? privateVoice;
  final bool Function()? consumeOpenRequest;
  final bool startOnOpen;

  @override
  ConsumerState<InlineVoicePlayer> createState() => _InlineVoiceState();
}

class _InlineVoiceState extends ConsumerState<InlineVoicePlayer> {
  final _owner = Object();
  int _attempt = 0;
  bool _saveOnly = false;

  @override
  void initState() {
    super.initState();
    final consume = widget.consumeOpenRequest;
    if (widget.privateVoice == null && widget.startOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _canStartPlayback(context)) {
          _start();
        }
      });
      return;
    }
    if (widget.privateVoice == null || consume == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!consume() || !mounted || !_canStartPlayback(context)) {
        return;
      }
      _start();
    });
  }

  void _start({bool saveOnly = false}) {
    ref.read(_voiceRequests).pending = null;
    if (widget.privateVoice == null && isEncryptedMedia(widget.attach)) {
      _encryptedNotice(context);
      return;
    }
    _saveOnly = saveOnly;
    if (ref.read(_activeVoice) == _owner) {
      // Retry with a new HTTP client and temporary file.
      setState(() => _attempt++);
    } else {
      ref.read(_activeVoice.notifier).state = _owner;
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(_activeVoice.select((value) => value == _owner));
    if (!active) {
      final row = _VoiceRow(
        durationMs: widget.attach.durationMs,
        onTap: _start,
      );
      if (widget.privateVoice != null || isEncryptedMedia(widget.attach)) {
        return row;
      }
      return Row(
        children: [
          Expanded(child: row),
          IconButton(
            tooltip: uiText("Сохранить копию"),
            onPressed: () => _start(saveOnly: true),
            icon: const Icon(Icons.save_alt),
          ),
        ],
      );
    }
    return _Playback(
      key: ValueKey(_attempt),
      attach: widget.attach,
      chatId: widget.chatId,
      messageId: widget.messageId,
      voiceOwner: _owner,
      retry: () => _start(saveOnly: _saveOnly),
      privateVoice: widget.privateVoice,
      saveOnly: _saveOnly,
    );
  }
}

class _VoiceRow extends StatelessWidget {
  const _VoiceRow({
    required this.durationMs,
    required this.onTap,
    this.value,
    this.loading = false,
    this.privateLoading = false,
    this.progress,
    this.error,
  });

  final int? durationMs;
  final VoidCallback onTap;
  final VideoPlayerValue? value;
  final bool loading;
  final bool privateLoading;
  final double? progress;
  final String? error;

  String _clock(int ms) {
    final seconds = ms ~/ 1000;
    return "${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}";
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final v = value;
    final total =
        v != null && v.duration.inMilliseconds > 1
            ? v.duration.inMilliseconds
            : durationMs ?? 0;
    final elapsed = (v?.position.inMilliseconds ?? 0).clamp(
      0,
      total < 0 ? 0 : total,
    );
    final playing = v?.isPlaying == true;
    final action =
        error != null
            ? uiText("Повторить")
            : loading
            ? uiText("Отменить загрузку")
            : playing
            ? uiText("Пауза")
            : uiText("Воспроизвести аудио");
    final duration = total > 0 ? _clock(total) : '--:--';
    final label = v == null ? duration : '${_clock(elapsed)} / $duration';
    // Keep the circular control and row height stable, including while loading.
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            Icon(
              error != null
                  ? Icons.refresh_rounded
                  : loading
                  ? Icons.cancel
                  : playing
                  ? Icons.pause_circle_filled
                  : Icons.play_circle_fill,
              semanticLabel: action,
              size: 36,
              color: scheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(color: scheme.error, fontSize: 12),
                    )
                  else ...[
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      children: [
                        Text(
                          privateLoading
                              ? uiText("Расшифровка…")
                              : uiText("Аудио"),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        Text(
                          label,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    LinearProgressIndicator(
                      minHeight: 3,
                      borderRadius: BorderRadius.circular(3),
                      value:
                          loading
                              ? progress
                              : total > 0
                              ? elapsed / total
                              : 0,
                      color: scheme.primary,
                      backgroundColor: scheme.primary.withValues(alpha: 0.21),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef VideoLinks = ({VoidCallback jump, VoidCallback forward});

class MediaPlayerScreen extends StatelessWidget {
  const MediaPlayerScreen._(
    this.attach,
    this.chatId,
    this.messageId,
    this.album,
    this.links,
  );
  final VideoLinks? links;
  final List<MaxAttach> album;

  final MaxAttach attach;
  final int chatId;
  final int? messageId;

  static void open(
    BuildContext context,
    MaxAttach attach,
    int chatId,
    int? messageId, {
    List<MaxAttach> album = const [],
    VideoLinks? links,
  }) {
    if (isEncryptedMedia(attach)) {
      _encryptedNotice(context);
      return;
    }
    if (attach.type != MaxAttachType.video &&
        attach.type != MaxAttachType.videoMsg) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => MediaPlayerScreen._(attach, chatId, messageId, album, links),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _Playback(
    attach: attach,
    chatId: chatId,
    messageId: messageId,
    album: album,
    links: links,
  );
}

class _Playback extends ConsumerStatefulWidget {
  const _Playback({
    super.key,
    required this.attach,
    required this.chatId,
    required this.messageId,
    this.voiceOwner,
    this.retry,
    this.privateVoice,
    this.saveOnly = false,
    this.album = const [],
    this.links,
  });
  final VideoLinks? links;
  final List<MaxAttach> album;
  final MaxAttach attach;
  final int chatId;
  final int? messageId;
  final Object? voiceOwner;
  final VoidCallback? retry;
  final Future<RevealedFile> Function()? privateVoice;
  final bool saveOnly;

  @override
  ConsumerState<_Playback> createState() => _MediaPlayerState();
}

class _MediaPlayerState extends ConsumerState<_Playback>
    with WidgetsBindingObserver {
  static const _maxBytes = 1024 * 1024 * 1024;
  static const _timeout = Duration(seconds: 30);
  // Only client-defined codes, never raw decoder messages, URLs or file names.
  String _audioFormat = 'OTHER';
  String get _failure => _playerError(PlaybackStage.play);
  String _playerError(PlaybackStage stage) {
    if (!_audio) return stage.description;
    final action = stage == PlaybackStage.decode ? 'INIT' : 'PLAY';
    return '${stage.description} [AUD-$_audioFormat-$action]';
  }

  final _http = http.Client();
  LocalPlayback? _player;
  File? _source;
  String? _suffix;
  bool _saving = false;
  Directory? _temporary;
  PrivateMedia? _privateSource;
  String? _error;
  double? _progress;
  bool _ready = false;
  bool _closed = false;
  bool _autoplay = true;
  bool _voiceStarted = false;
  bool get _audio => widget.voiceOwner != null;
  bool get _current =>
      !_closed && (!_audio || ref.read(_activeVoice) == widget.voiceOwner);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_prepare());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.of(context)) _autoplay = false;
    if (_audio && ModalRoute.isCurrentOf(context) == false && !_closed) {
      _close();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(_activeVoice) == widget.voiceOwner) {
          ref.read(_activeVoice.notifier).state = null;
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closed) return;
    // A delayed decoder can finish between resume and the first locked frame.
    if (state != AppLifecycleState.resumed) _autoplay = false;
    if (_audio &&
        state != AppLifecycleState.resumed &&
        (!_saving || state == AppLifecycleState.detached)) {
      _close();
      if (ref.read(_activeVoice) == widget.voiceOwner) stopChatAudio(ref);
      return;
    }
    if (state != AppLifecycleState.resumed &&
        _player?.state.value.isPlaying == true) {
      unawaited(_control(_player!.pause));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close();
    super.dispose();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _http.close();
    unawaited(_release());
  }

  Future<void> _release({bool keepDownload = false}) async {
    final controller = _player;
    _player = null;
    final dir = keepDownload ? null : _temporary;
    if (!keepDownload) {
      _source = null;
      _temporary = null;
    }
    final privateFile = _privateSource;
    _privateSource = null;
    try {
      await controller?.dispose().timeout(const Duration(seconds: 3));
    } catch (_) {
      // The platform player may already have been torn down.
    }
    await privateFile?.dispose();
    if (dir != null) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // App cache is reclaimable even if the platform still holds a handle.
      }
    }
  }

  bool _voiceAac(String? suffix) => _audio && suffix == '.aac';

  Future<PrivateMedia?> _stageAac(Directory cache, Uint8List bytes) async {
    final packed = wrapAdtsVoice(bytes);
    _audioFormat = packed == null ? 'AAC' : 'M4A';
    if (packed == null) return null;
    try {
      return await PrivateMedia.create(
        cache: cache,
        name: 'audio.m4a',
        bytes: packed,
      );
    } finally {
      packed.fillRange(0, packed.length, 0);
    }
  }

  Future<PrivateMedia?> _stageOrdinaryAac(Directory cache, File file) async {
    try {
      final input = await file.open();
      final Uint8List bytes;
      try {
        final size = await input.length();
        if (size > maxAdtsVoiceBytes) return null;
        bytes = await input.read(size);
        if (bytes.length != size) return null;
      } finally {
        await input.close();
      }
      if (!_current) return null;
      return await _stageAac(cache, bytes);
    } on FileSystemException {
      // The original download can still play when cache storage is full.
      return null;
    }
  }

  Future<void> _prepare() async {
    final client = ref.read(maxClientProvider);
    final account = client.myProfileId;
    final a = widget.attach;
    var stage = PlaybackStage.file;
    try {
      if (account == null || account <= 0) {
        throw _MediaError(uiText("Сеанс завершён. Откройте чат заново."));
      }
      final cache = await getTemporaryDirectory();
      File? source;
      final path = a.localPath;
      final reveal = widget.privateVoice;
      if (reveal != null) {
        if (!_current || client.myProfileId != account) return;
        final clear = await reveal();
        if (!_current || client.myProfileId != account) return;
        final suffix = privateVoiceSuffix(clear);
        if (suffix == null) throw _MediaError(PlaybackStage.decode.description);
        final packed =
            _voiceAac(suffix) ? await _stageAac(cache, clear.data) : null;
        final temporary =
            packed ??
            await PrivateMedia.create(
              cache: cache,
              name: 'audio$suffix',
              bytes: clear.data,
            );
        if (!_current || client.myProfileId != account) {
          await temporary.dispose();
          return;
        }
        _privateSource = temporary;
        source = temporary.file;
      } else if (path != null) {
        final support = await getApplicationSupportDirectory();
        final media = Directory(
          p.join(support.path, 'Maxim', '$account', 'maxim_media'),
        );
        source =
            await localMediaFile(path, media) ??
            await localMediaFile(path, cache);
      }
      if (!_current || client.myProfileId != account) return;
      if (source == null) {
        stage = PlaybackStage.download;
        bool current() => _current && client.myProfileId == account;
        final response = await openPlaybackStream(
          a,
          httpClient: _http,
          current: current,
          refresh: () async {
            stage = PlaybackStage.link;
            final repo = await ref.read(messagesRepositoryProvider.future);
            if (!current() || !identical(client, repo.client)) {
              throw _unavailable;
            }
            final result = await repo.playbackInfo(
              a,
              owner: account,
              chatId: widget.chatId,
              messageId: widget.messageId,
            );
            stage = PlaybackStage.download;
            return result;
          },
        );
        source = await _download(
          response,
          cache,
          current,
          audio: _audio,
          created: (dir) => _temporary = dir,
          progress: (value) {
            if (mounted && current() && value - (_progress ?? -1) >= 0.01) {
              setState(() => _progress = value);
            }
          },
        );
      }
      if (!_current || client.myProfileId != account) return;
      stage = PlaybackStage.file;
      if (!await source.exists() || await source.length() == 0) {
        throw _MediaError(uiText("Файл записи пуст или больше недоступен."));
      }
      if (!_current || client.myProfileId != account) return;
      stage = PlaybackStage.decode;
      if (reveal == null) {
        final header = await source
            .openRead(0, 12)
            .fold<List<int>>(<int>[], (bytes, chunk) => bytes..addAll(chunk));
        _suffix = windowsMediaSuffix(header, audio: _audio);
        if (Platform.isWindows && _suffix == null) {
          throw const FormatException();
        }
        _suffix ??= _audio ? '.m4a' : '.mp4';
        if (!_current || client.myProfileId != account) return;
        _source = source;
        if (widget.saveOnly) {
          await _save();
          if (_current) stopChatAudio(ref);
          return;
        }
        // Keep _source and _suffix pointing to the original for export.
        if (_voiceAac(_suffix)) {
          final packed = await _stageOrdinaryAac(cache, source);
          if (!_current || client.myProfileId != account) {
            await packed?.dispose();
            return;
          }
          if (packed != null) {
            _privateSource = packed;
            source = packed.file;
          }
        }
      }
      final player =
          _audio
              ? ref.read(voicePlaybackProvider)(source)
              : LocalPlayback.standard(source);
      _player = player;
      await player.initialize().timeout(_timeout);
      if (!mounted || !_current || client.myProfileId != account) return;
      if (reveal != null) _watchPrivateVoice(player);
      setState(() => _ready = true);
      if (_autoplay && _canStartPlayback(context)) {
        stage = PlaybackStage.play;
        await player.play();
      }
    } catch (e) {
      if (!_closed) {
        final message = stage.describe(e);
        final playerFailed =
            (stage == PlaybackStage.decode || stage == PlaybackStage.play) &&
            message == stage.description;
        setState(() => _error = playerFailed ? _playerError(stage) : message);
      }
    } finally {
      _http.close();
      if (!_closed && client.myProfileId != account) {
        setState(() => _error = uiText("Сеанс завершён. Откройте чат заново."));
      }
      if (!_current || client.myProfileId != account) {
        await _release();
      } else if (_error != null) {
        // A complete ordinary file can be saved even on devices without a
        // compatible decoder. Private playback copies are always destroyed.
        await _release(keepDownload: _source != null);
      }
    }
  }

  void _watchPrivateVoice(LocalPlayback controller) {
    final player = controller.state;
    // The position poll in video_player also sets isCompleted when it clamps
    // the position to a missing or underestimated duration. The real end
    // event additionally stops playback. A user pause is not an end event.
    bool ended() =>
        _voiceStarted && player.value.isCompleted && !player.value.isPlaying;
    void changed() {
      if (player.value.isPlaying) _voiceStarted = true;
      if (!player.value.hasError && !ended()) return;
      scheduleMicrotask(() async {
        if (!_current || !identical(_player, controller)) return;
        if (player.value.hasError) {
          setState(() => _error = _failure);
          await _release();
        } else if (ended()) {
          // A newer tap may still be waiting on a download or password.
          ref.read(_activeVoice.notifier).state = null;
        }
      });
    }

    player.addListener(changed);
    changed();
  }

  static Future<File> _download(
    http.StreamedResponse response,
    Directory cache,
    bool Function() current, {
    required bool audio,
    required void Function(Directory) created,
    void Function(double)? progress,
  }) async {
    final length = response.contentLength;
    final mime =
        response.headers['content-type']?.split(';').first.toLowerCase();
    if (!current() ||
        length == 0 ||
        mime?.contains('mpegurl') == true ||
        mime?.contains('dash+xml') == true) {
      await response.stream.listen(null).cancel();
      throw _unavailable;
    }
    if (length != null && length > _maxBytes) {
      await response.stream.listen(null).cancel();
      throw _tooLarge;
    }
    final dir = await cache.createTemp('maxim-play-');
    created(dir);
    if (!current()) {
      await response.stream.listen(null).cancel();
      throw _unavailable;
    }
    final extension = switch (mime) {
      'audio/ogg' || 'application/ogg' => '.ogg',
      'audio/mpeg' => '.mp3',
      'audio/wav' => '.wav',
      'audio/aac' => '.aac',
      'video/webm' => '.webm',
      'video/quicktime' => '.mov',
      _ => audio ? '.m4a' : '.mp4',
    };
    final file = File(p.join(dir.path, 'media$extension'));
    final sink = file.openWrite();
    var received = 0;
    try {
      await sink.addStream(
        response.stream.timeout(_timeout).map((chunk) {
          if (!current()) throw _unavailable;
          received += chunk.length;
          if (received > _maxBytes) throw _tooLarge;
          if (length != null && received <= length) {
            progress?.call(received / length);
          }
          return chunk;
        }),
      );
    } finally {
      await sink.close();
    }
    if (received == 0 || (length != null && length != received)) {
      throw _MediaError(
        uiText("Запись скачалась не полностью. Попробуйте ещё раз."),
      );
    }
    return file;
  }

  static _MediaError get _tooLarge => _MediaError(
    uiText("Запись больше 1 ГБ. Встроенный плеер не может её загрузить."),
  );

  Future<void> _control(Future<void> Function() action) async {
    if (!_current) return;
    try {
      await action();
    } catch (_) {
      if (!_closed) {
        setState(() => _error = _failure);
        await _release(keepDownload: _source != null);
      }
    }
  }

  Future<void> _save() async {
    final source = _source;
    if (source == null || _saving || !_current) return;
    final client = ref.read(maxClientProvider);
    final account = client.myProfileId;
    bool current() =>
        mounted &&
        _current &&
        account != null &&
        client.myProfileId == account &&
        _source == source;
    setState(() => _saving = true);
    try {
      if (!_audio) {
        await MessageMedia(
          widget.chatId,
          widget.messageId,
          widget.album,
        ).save(context, ref, widget.attach, current: current, source: source);
        return;
      }
      final saved = await saveAttachment(
        name: 'audio$_suffix',
        source: source,
        current: current,
      );
      if (mounted && saved && current()) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(uiText("Готово"))));
      }
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(uiText("Не удалось сохранить копию."))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _videoAction(String action) async {
    if (!mounted || _audio || _saving || isEncryptedMedia(widget.attach)) {
      return;
    }
    final links = widget.links;
    if (links != null && (action == 'jump' || action == 'forward')) {
      Navigator.pop(context);
      (action == 'jump' ? links.jump : links.forward)();
      return;
    }
    final source = _source;
    if (action != 'share' || source == null || !_current) return;
    await shareMessageFiles(
      context,
      ref,
      [
        MessageMedia(widget.chatId, widget.messageId, [widget.attach]),
      ],
      current: () => mounted && _current && _source == source,
      viewerSource: source,
    );
  }

  Widget _saveButton() => IconButton(
    tooltip: uiText("Сохранить копию"),
    onPressed: _saving ? null : _save,
    icon:
        _saving
            ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
            : const Icon(Icons.save_alt),
  );

  Widget _withSave(Widget row) =>
      _source == null
          ? row
          : Row(children: [Expanded(child: row), _saveButton()]);

  @override
  Widget build(BuildContext context) {
    final player = _player;
    final error = _error;
    if (_audio) {
      ref.listen(_activeVoice, (_, owner) {
        if (owner != widget.voiceOwner) _close();
      });
      if (error != null) {
        return _withSave(
          _VoiceRow(
            durationMs: widget.attach.durationMs,
            error: error,
            onTap: widget.retry!,
          ),
        );
      }
      if (!_ready || player == null) {
        return _VoiceRow(
          durationMs: widget.attach.durationMs,
          loading: true,
          privateLoading: widget.privateVoice != null,
          progress: _progress,
          onTap: () => stopChatAudio(ref),
        );
      }
      final row = ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: player.state,
        builder:
            (_, value, __) => _VoiceRow(
              durationMs: widget.attach.durationMs,
              value: value,
              error: value.hasError ? _failure : null,
              onTap:
                  value.hasError
                      ? widget.retry!
                      : () {
                        _voiceStarted = false;
                        _control(value.isPlaying ? player.pause : player.play);
                      },
            ),
      );
      return _withSave(row);
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(uiText("Видео")),
        actions: [
          if (_source != null) _saveButton(),
          if (widget.links != null ||
              (_source != null && OutgoingFiles.supported))
            PopupMenuButton<String>(
              tooltip: uiText("Другие действия"),
              onSelected: _videoAction,
              enabled: !_saving,
              itemBuilder:
                  (_) => [
                    if (_source != null && OutgoingFiles.supported)
                      PopupMenuItem(
                        value: 'share',
                        child: Text(uiText("Поделиться")),
                      ),
                    if (widget.links != null) ...[
                      PopupMenuItem(
                        value: 'jump',
                        child: Text(uiText("Перейти к сообщению")),
                      ),
                      PopupMenuItem(
                        value: 'forward',
                        child: Text(uiText("Переслать видео")),
                      ),
                    ],
                  ],
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child:
              error != null
                  ? _notice(error)
                  : !_ready || player == null
                  ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(value: _progress),
                      const SizedBox(height: 16),
                      Text(uiText("Загрузка записи…")),
                    ],
                  )
                  : ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: player.state,
                    builder: (context, value, _) {
                      if (value.hasError) return _notice(_failure);
                      return Column(
                        children: [
                          Expanded(
                            child: Center(
                              child: AspectRatio(
                                aspectRatio: value.aspectRatio,
                                child: VideoPlayer(player.video!),
                              ),
                            ),
                          ),
                          if (value.isBuffering)
                            const LinearProgressIndicator(),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 16, 16),
                            child: Row(
                              children: [
                                IconButton.filled(
                                  tooltip:
                                      value.isPlaying
                                          ? uiText("Пауза")
                                          : uiText("Воспроизвести"),
                                  icon: Icon(
                                    value.isPlaying
                                        ? Icons.pause
                                        : Icons.play_arrow,
                                  ),
                                  onPressed:
                                      () => _control(
                                        value.isPlaying
                                            ? player.pause
                                            : player.play,
                                      ),
                                ),
                                Expanded(
                                  child: Slider(
                                    value:
                                        value.position.inMilliseconds
                                            .clamp(
                                              0,
                                              value.duration.inMilliseconds,
                                            )
                                            .toDouble(),
                                    max:
                                        value.duration.inMilliseconds
                                            .toDouble(),
                                    onChanged:
                                        (ms) => _control(
                                          () => player.video!.seekTo(
                                            Duration(milliseconds: ms.round()),
                                          ),
                                        ),
                                  ),
                                ),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth:
                                        MediaQuery.sizeOf(context).width * .34,
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      '${_time(value.position)} / ${_time(value.duration)}',
                                    ),
                                  ),
                                ),
                                if (widget.links != null)
                                  IconButton(
                                    tooltip: uiText("Переслать видео"),
                                    onPressed:
                                        _saving
                                            ? null
                                            : () => _videoAction('forward'),
                                    icon: const Icon(Icons.forward_outlined),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
        ),
      ),
    );
  }

  Widget _notice(String message) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(message, textAlign: TextAlign.center),
  );

  String _time(Duration d) =>
      "${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}";
}

class _MediaError implements Exception {
  const _MediaError(this.message);
  final String message;
}
