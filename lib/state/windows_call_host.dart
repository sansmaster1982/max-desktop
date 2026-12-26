import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import 'ios_call_page.dart';

// The renderer receives only static assets, the public call configuration and
// responses approved by ordinary_call.dart. No shell, temporary HTML or port.
final class WindowsCallHost {
  WindowsCallHost({
    required this.check,
    required this.access,
    required this.video,
    required this.mayCapture,
    required this.receive,
    required this.failed,
  });

  final bool check;
  final bool access;
  final bool video;
  final bool Function() mayCapture;
  final Future<void> Function(MethodCall) receive;
  final void Function(String) failed;
  final _origins = <String>{};
  Process? _process;
  Directory? _profile;
  bool _armed = false;
  bool _closing = false;
  Future<void>? _closingFuture;

  static const _libraries = {
    'Microsoft.Web.WebView2.Core.dll':
        'acdd517b951829f763d1255f32df1e6a936cb8623a7ebff6b8b24172dede6bd6',
    'WebView2Loader.dll':
        'd3fce90bdeecb08596e377dea6a316354dd8949e32ff09b89d51be00c14e21b6',
  };

  static Map<String, String> environment(Map<String, String> source) {
    const keep = {
      'WINDIR',
      'SYSTEMROOT',
      'SYSTEMDRIVE',
      'PROGRAMFILES',
      'PROGRAMFILES(X86)',
      'PROGRAMW6432',
      'PROGRAMDATA',
      'USERPROFILE',
      'APPDATA',
      'LOCALAPPDATA',
      'TEMP',
      'TMP',
      'OS',
      'PROCESSOR_ARCHITECTURE',
      'NUMBER_OF_PROCESSORS',
    };
    final env = {
      for (final item in source.entries)
        if (keep.contains(item.key.toUpperCase()))
          item.key.toUpperCase(): item.value,
    };
    env['PATH'] = path.windows.join(
      env['SYSTEMROOT'] ?? r'C:\Windows',
      'System32',
    );
    return env;
  }

  static Future<File> executable(Directory folder) async {
    if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !path.equals(folder.path, await folder.resolveSymbolicLinks())) {
      throw const FileSystemException();
    }
    const exe = 'MAXIM.CallHost.exe';
    final missing = {exe, ..._libraries.keys};
    await for (final entry in folder.list(followLinks: false)) {
      final name = path.basename(entry.path);
      if (entry is! File ||
          !missing.remove(name) ||
          await entry.length() > 4 * 1024 * 1024 ||
          await entry.length() == 0) {
        throw const FileSystemException();
      }
      if (name != exe &&
          (await sha256.bind(entry.openRead()).first).toString() !=
              _libraries[name]) {
        throw const FileSystemException();
      }
    }
    if (missing.isNotEmpty) throw const FileSystemException();
    return File(path.normalize(path.join(folder.path, exe)));
  }

  Future<void> open(String language) async {
    final program = await executable(
      Directory(
        path.join(File(Platform.resolvedExecutable).parent.path, 'call_host'),
      ),
    );
    await _start(program, await IosCallPage.loadAssets(), language);
  }

  @visibleForTesting
  Future<void> checkLocalAssets(
    Directory folder,
    Map<String, Uint8List> files,
  ) async {
    if (!check || access || video) throw const FormatException();
    await _start(await executable(folder), files, 'ru');
  }

  Future<void> _start(
    File program,
    Map<String, Uint8List> assets,
    String language,
  ) async {
    if (_closing) return;
    _profile = await Directory.systemTemp.createTemp('maxim-call-');
    if (_closing) return _removeProfile();
    final process = await Process.start(
      program.path,
      const [],
      workingDirectory: program.parent.path,
      includeParentEnvironment: false,
      environment: environment(Platform.environment),
    );
    _process = process;
    process.stderr.drain<void>().catchError((Object _) {});
    process.stdin.done.catchError((Object _) => _fail());
    packets(process.stdout).listen(
      _handle,
      onError: (Object _) => _fail(),
      onDone: _fail,
      cancelOnError: true,
    );
    if (_closing) {
      process.kill();
      return;
    }
    for (final file in assets.entries) {
      _write({
        'type': 'asset',
        'name': file.key,
        'base64': base64Encode(file.value),
      });
    }
    _write({
      'type': 'init',
      'profile': _profile!.path,
      'check': check,
      'access': access,
      'video': video,
      'language': language,
    });
    await process.stdin.flush().timeout(const Duration(seconds: 5));
  }

  // Bound the line before decoding JSON, even if the process never sends LF.
  static Stream<Map<String, dynamic>> packets(Stream<List<int>> input) async* {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in input) {
      int offset = 0;
      while (offset < chunk.length) {
        final newline = chunk.indexOf(10, offset);
        final end = newline < 0 ? chunk.length : newline;
        if (bytes.length + end - offset > 2 * 1024 * 1024) {
          throw const FormatException();
        }
        bytes.add(chunk.sublist(offset, end));
        if (newline < 0) break;
        final packet = jsonDecode(utf8.decode(bytes.takeBytes()));
        if (packet is! Map<String, dynamic>) throw const FormatException();
        yield packet;
        offset = newline + 1;
      }
    }
    if (bytes.isNotEmpty) throw const FormatException();
  }

  void _write(Map<String, Object?> packet) {
    if (_closing || _process == null) throw const FileSystemException();
    final data = utf8.encode(jsonEncode(packet));
    if (data.length > 6 * 1024 * 1024) throw const FormatException();
    _process!.stdin
      ..add(data)
      ..add(const [10]);
  }

  static String origin(String raw) {
    final uri = Uri.parse(raw);
    if (!{'https', 'wss'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host) ||
        uri.host.endsWith('.') ||
        RegExp(r'[\x00-\x20\\@]').hasMatch(raw.split('?').first) ||
        uri.hasPort && (uri.port <= 0 || uri.port > 65535)) {
      throw const FormatException();
    }
    final port = uri.hasPort && uri.port != 443 ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port';
  }

  void allowOrigins(Iterable<String> addresses) {
    if (check || _closing || (access && _armed)) throw const FormatException();
    _origins.addAll(addresses.map(origin));
    if (_origins.isEmpty || _origins.length > (access ? 1 : 3)) {
      throw const FormatException();
    }
    _armed = true;
    _write({'type': 'gate', 'armed': true, 'origins': _origins.toList()});
  }

  bool canGrant(Object? device) =>
      !check &&
      !access &&
      !_closing &&
      _armed &&
      mayCapture() &&
      (device == 'microphone' || video && device == 'camera');

  void _handle(Map<String, dynamic> packet) {
    if (_closing) return;
    try {
      switch (packet['type']) {
        case 'message':
          final data = packet['data'];
          if (data is! Map) throw const FormatException();
          unawaited(receive(MethodCall('message', jsonEncode(data))));
        case 'permission':
          final id = packet['id'];
          if (id is! int || id <= 0 || id >= (1 << 31)) {
            throw const FormatException();
          }
          _write({
            'type': 'permission',
            'id': id,
            'allow': canGrant(packet['device']),
          });
        case 'closed':
          unawaited(receive(const MethodCall('closed')));
        case 'error':
          _fail(packet['code'] == 'runtime' ? 'runtime' : 'renderer');
        default:
          _fail();
      }
    } catch (_) {
      _fail();
    }
  }

  void _fail([String code = 'renderer']) {
    if (!_closing) failed(code);
  }

  void post(Map<String, Object?> data) {
    _write({'type': 'post', 'data': data});
  }

  Future<void> close() => _closingFuture ??= _shutdown();

  Future<void> _shutdown() async {
    _closing = true;
    _armed = false;
    final child = _process;
    if (child != null) {
      try {
        child.stdin.add(utf8.encode('{"type":"close"}\n'));
        await child.stdin.close().timeout(const Duration(milliseconds: 400));
      } catch (_) {}
      try {
        await child.exitCode.timeout(const Duration(seconds: 4));
      } on TimeoutException {
        child.kill();
        try {
          await child.exitCode.timeout(const Duration(seconds: 1));
        } catch (_) {}
      }
    }
    await _removeProfile();
  }

  @visibleForTesting
  Directory? get profile => _profile;

  Future<void> _removeProfile() async {
    final profile = _profile;
    if (profile == null ||
        !path.basename(profile.path).startsWith('maxim-call-')) {
      return;
    }
    for (final delay in [0, 350, 350, 700, 1000, 2000, 3000, 4500]) {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      try {
        if (!await profile.exists() ||
            !path.equals(
              await profile.resolveSymbolicLinks(),
              path.join(
                await Directory.systemTemp.resolveSymbolicLinks(),
                path.basename(profile.path),
              ),
            )) {
          return;
        }
        await profile.delete(recursive: true);
        return;
      } on FileSystemException {
        // Chromium may still hold handles briefly after controller.Close().
      }
    }
  }
}
