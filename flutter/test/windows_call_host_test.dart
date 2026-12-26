import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/windows_call_host.dart';
import 'package:path/path.dart' as path;

void main() {
  test('child process receives only Windows runtime variables', () {
    final result = WindowsCallHost.environment({
      'SystemRoot': r'C:\Windows',
      'temp': r'C:\Temp',
      'PATH': 'untrusted',
      'WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS': '--test',
      'WEBVIEW2_USER_DATA_FOLDER': 'private',
      'MAX_TOKEN': 'private',
      'COMPLUS_ApplicationMigrationRuntimeActivationConfigPath': 'untrusted',
    });
    expect(result, {
      'SYSTEMROOT': r'C:\Windows',
      'TEMP': r'C:\Temp',
      'PATH': r'C:\Windows\System32',
    });
  });

  test('gate only receives secure origins and strips signaling query data', () {
    expect(
      WindowsCallHost.origin(
        'wss://CALLS.example.test:443/start?ticket=private',
      ),
      'wss://calls.example.test',
    );
    expect(
      WindowsCallHost.origin('https://calls.example.test:444/start'),
      'https://calls.example.test:444',
    );
    for (final value in [
      'http://calls.test',
      'ws://calls.test',
      'https://user@calls.test',
      'https://calls.test;*',
      'https://calls.test:65536',
      'https://calls.test/#x',
      'https://calls.test./',
      r'https://calls.test\x',
    ]) {
      expect(() => WindowsCallHost.origin(value), throwsFormatException);
    }
  });

  test('handles split UTF-8 and multiple messages in one pipe chunk', () async {
    final data = utf8.encode('{"name":"да"}\n{"type":"closed"}\n');
    final split = data.indexOf(0xd0) + 1;
    final messages =
        await WindowsCallHost.packets(
          Stream.fromIterable([data.sublist(0, split), data.sublist(split)]),
        ).toList();
    expect(messages, [
      {'name': 'да'},
      {'type': 'closed'},
    ]);
  });

  test('rejects incomplete, malformed and oversized pipe messages', () async {
    for (final bytes in [
      utf8.encode('{}'),
      utf8.encode('[]\n'),
      [255, 10],
      Uint8List(2097153),
    ]) {
      await expectLater(
        WindowsCallHost.packets(Stream.value(bytes)).toList(),
        throwsFormatException,
      );
    }
  });

  test('an incomplete installation fails before executing anything', () async {
    final dir = await Directory.systemTemp.createTemp('maxim-host-test-');
    addTearDown(() => dir.delete(recursive: true));
    for (final name in [
      'MAXIM.CallHost.exe',
      'Microsoft.Web.WebView2.Core.dll',
      'WebView2Loader.dll',
    ]) {
      await File(path.join(dir.path, name)).writeAsString('fixture');
      await expectLater(
        WindowsCallHost.executable(dir),
        throwsA(isA<FileSystemException>()),
      );
    }
  });

  test(
    'Windows WebView2 passes real two-way synthetic audio and video, then hangs up',
    () async {
      final files = <String, Uint8List>{
        for (final name in [
          'index.html',
          'adapter.js',
          'main.mjs',
          'session.mjs',
        ])
          name: await File('assets/calls_web/$name').readAsBytes(),
        'vendor/BgEk880G.js': utf8.encode('export {};'),
        'vendor/C5-Rnmn1.js':
            await File('test/fixtures/windows_loopback.mjs').readAsBytes(),
      };
      final end = Completer<void>();
      final events = <String>[];
      late final WindowsCallHost host;
      void failCheck(String reason) {
        if (!end.isCompleted) end.completeError(StateError(reason));
      }

      void command(String method, List<Object> args) {
        host.post({'type': 'command', 'method': method, 'args': args});
      }

      host = WindowsCallHost(
        check: true,
        access: false,
        video: false,
        mayCapture: () => false,
        failed: failCheck,
        receive: (call) async {
          if (end.isCompleted) return;
          if (call.method != 'message') return failCheck('Unexpected close');
          final d = jsonDecode(call.arguments as String) as Map;
          if (d['type'] == 'rpc' && d['op'] == 'call_token') {
            host.post({
              'type': 'reply',
              'id': d['id'],
              'raw': '{"ok":true,"result":{"token":"offline-test"}}',
            });
            return;
          }
          final event = (d['name'] ?? d['event']) as String?;
          if (event == null) return failCheck('Missing event');
          events.add(event);
          switch (event) {
            case 'ready':
              command('launch', [
                {
                  'mode': 'outgoing',
                  'generation': 1,
                  'isVideo': true,
                  'contactId': 1,
                },
                {
                  'appVersion': 'test',
                  'apiKey': 'fixture',
                  'apiBaseUrl': 'https://offline.invalid',
                },
              ]);
            case 'ringing' || 'closed':
              break;
            case 'active':
              command('audio', [false]);
            case 'audio_off':
              command('video', [false]);
            case 'video_off':
              command('audio', [true]);
            case 'audio_on':
              command('video', [true]);
            case 'video_on':
              command('stopTracks', []);
              command('hangup', []);
            case 'ended':
              end.complete();
            default:
              failCheck('Unexpected event: $event');
          }
        },
      );
      addTearDown(host.close);
      expect(host.canGrant('camera'), isFalse);
      expect(host.canGrant('microphone'), isFalse);
      await host.checkLocalAssets(
        Directory(
          const String.fromEnvironment(
            'MAXIM_CALLHOST_DIR',
            defaultValue: 'build/windows_call_test/call_host',
          ),
        ).absolute,
        files,
      );
      await end.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () => throw StateError('Timed out after $events'),
      );
      expect(events, [
        'ready',
        'ringing',
        'active',
        'audio_off',
        'video_off',
        'audio_on',
        'video_on',
        'closed',
        'ended',
      ]);
      await host.close();
      expect(await host.profile!.exists(), isFalse);
    },
    timeout: const Timeout(Duration(seconds: 75)),
    skip:
        !Platform.isWindows ||
        !const bool.fromEnvironment('MAXIM_CALLHOST_TEST'),
  );

  // Opt in after building the host into build/windows_call_test.
  test(
    'real WebView2 loads only local fixtures and disposes its temporary profile',
    () async {
      final files = <String, Uint8List>{
        for (final name in [
          'index.html',
          'adapter.js',
          'main.mjs',
          'session.mjs',
        ])
          name: await File('assets/calls_web/$name').readAsBytes(),
        'vendor/BgEk880G.js': utf8.encode('export const fixture = true;'),
        'vendor/C5-Rnmn1.js': utf8.encode('''
        import {fixture} from './BgEk880G.js';
        export const MediaOption = {AUDIO:1,VIDEO:2};
        export function init() {throw Error('disabled');}
        export {init as authorize, init as callTo, init as acceptCall,
          init as declineCall, init as hangup, init as processPush,
          init as toggleLocalAudio, init as toggleLocalVideo};
      '''),
      };
      final completed = Completer<bool>();
      late final WindowsCallHost host;
      host = WindowsCallHost(
        check: true,
        access: false,
        video: false,
        mayCapture: () => false,
        receive: (call) async {
          if (call.method != 'message') return;
          final data = jsonDecode(call.arguments as String) as Map;
          if (data['type'] == 'report' && data['name'] == 'ready') {
            host.post({'type': 'check'});
          } else if (data['type'] == 'checked') {
            completed.complete(data['ok'] == true);
          } else if (!completed.isCompleted) {
            completed.completeError(StateError('Unexpected call event'));
          }
        },
        failed: (code) {
          if (!completed.isCompleted) completed.completeError(StateError(code));
        },
      );
      addTearDown(host.close);
      expect(host.canGrant('microphone'), isFalse);
      expect(host.canGrant('camera'), isFalse);
      expect(
        () => host.allowOrigins(['https://example.test']),
        throwsFormatException,
      );
      await host.checkLocalAssets(
        Directory(
          const String.fromEnvironment(
            'MAXIM_CALLHOST_DIR',
            defaultValue: 'build/windows_call_test/call_host',
          ),
        ).absolute,
        files,
      );
      expect(
        await completed.future.timeout(const Duration(seconds: 15)),
        isTrue,
      );
      await host.close();
      expect(await host.profile!.exists(), isFalse);
    },
    timeout: const Timeout(Duration(seconds: 75)),
    skip:
        !Platform.isWindows ||
        !const bool.fromEnvironment('MAXIM_CALLHOST_TEST'),
  );
}
