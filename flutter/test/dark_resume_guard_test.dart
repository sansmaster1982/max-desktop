import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/core/device_auth.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/dark_chat.dart';
import 'package:maxim_messenger/state/device_protection.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/ui/widgets/dark_chat_bar.dart';

const _key = 'maxim_dm_v1_42_peer_77';
const _pausedSlot = 'maxim_dm_password_${_key}_paused';

class _Session extends SessionController {
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedIn);
}

class _Client extends Fake implements MaxClient {
  @override
  int? get myProfileId => 42;
}

class _Messages extends Fake implements MessagesRepository {
  @override
  Future<String?> darkBindingFor(int owner, int chatId, {int? hint}) async =>
      _key;
}

class _Device implements DeviceAuth {
  DeviceAuthResult result = DeviceAuthResult.verified;
  int prompts = 0;

  @override
  Future<DeviceAuthResult> verify(String reason) async {
    prompts++;
    return result;
  }
}

/// Distinguishes a presence check from actually obtaining the password.
class _AuditStorage extends MapView<String, String> {
  _AuditStorage() : super({_pausedSlot: 'not a valid password record'});
  int reads = 0;
  int writes = 0;

  @override
  String? operator [](Object? key) {
    if (key == _pausedSlot) reads++;
    return super[key];
  }

  @override
  void operator []=(String key, String value) {
    writes++;
    super[key] = value;
  }

  @override
  String? remove(Object? key) {
    writes++;
    return super.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _AuditStorage audit;
  setUp(() {
    audit = _AuditStorage();
    FlutterSecureStorage.setMockInitialValues(audit);
  });

  Future<DarkChat> open(
    Future<bool> Function(String) authorize, {
    Future<String> Function()? binding,
    Future<String> Function(String)? preference,
  }) async {
    final dark = DarkChat(
      binding: binding ?? () async => _key,
      authorizeResume: authorize,
      resolveProtectionBinding: preference,
    );
    addTearDown(dark.dispose);
    await dark.ready;
    return dark;
  }

  test(
    'Cancel leaves the paused record unread and untouched on every path',
    () async {
      final attempts = <String>[];
      final dark = await open((key) async {
        attempts.add(key);
        return false;
      });
      expect(dark.canResume, isTrue);
      expect(dark.protectionBinding, _key);
      expect(attempts, isEmpty);
      final revision = dark.revision;
      final cancelled = throwsA(isA<DarkResumeCancelled>());
      await expectLater(dark.resumeEncryption(revision), cancelled);
      await expectLater(dark.forgetPaused(revision), cancelled);
      await expectLater(dark.configure(revision, 'manual'), cancelled);
      expect(attempts, [_key, _key, _key]);
      expect(dark.current(revision), isTrue);
      expect(dark.busy, isFalse);
      expect(dark.canResume, isTrue);
      expect(dark.unlocked, isFalse);
      expect(audit.reads, 0);
      expect(audit.writes, 0);
    },
  );

  test(
    'Unavailable verification fails closed and allows another attempt',
    () async {
      var available = false;
      final dark = await open((_) async {
        if (!available) throw const DarkChatError('unavailable');
        return true;
      });
      await expectLater(
        dark.resumeEncryption(dark.revision),
        throwsA(
          isA<DarkChatError>().having(
            (e) => e.message,
            'reason',
            'unavailable',
          ),
        ),
      );
      expect(audit.reads, 0);
      expect(audit.writes, 0);
      expect(dark.busy, isFalse);
      expect(dark.canResume, isTrue);
      available = true;
      await dark.forgetPaused(dark.revision);
      expect(dark.canResume, isFalse);
      expect(audit.containsKey(_pausedSlot), isFalse);
    },
  );

  for (final changed in ['revision', 'account', 'chat', 'screen']) {
    test(
      'A stale approval releases no password when the $changed changes',
      () async {
        final prompt = Completer<bool>();
        final started = Completer<void>();
        var key = _key;
        var count = 0;
        final dark = await open((_) {
          count++;
          started.complete();
          return prompt.future;
        }, binding: () async => key);
        final revision = dark.revision;
        final pending = dark.resumeEncryption(revision);
        await started.future;
        expect(dark.busy, isTrue);
        await expectLater(
          dark.resumeEncryption(revision),
          throwsA(isA<DarkChatError>()),
        );
        expect(count, 1);
        if (changed == 'revision') {
          dark.lockForBackground();
        } else if (changed == 'screen') {
          dark.cancelPendingApproval();
        } else {
          key =
              changed == 'account'
                  ? 'maxim_dm_v1_99_peer_77'
                  : 'maxim_dm_v1_42_peer_78';
        }
        prompt.complete(true);
        await expectLater(pending, throwsA(isA<DarkChatError>()));
        expect(dark.unlocked, isFalse);
        expect(dark.busy, isFalse);
        expect(audit.reads, 0);
        expect(audit.writes, 0);
      },
    );
  }

  test(
    'Approval is checked once per enable, never on active chat load or pause',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final attempts = <String>[];
      Future<bool> approve(String binding) async {
        attempts.add(binding);
        return true;
      }

      final first = await open(approve);
      await first.configure(first.revision, 'test phrase', remember: true);
      final fingerprint = first.fingerprint;
      final restored = await open(approve);
      expect(restored.unlocked, isTrue);
      await restored.configure(restored.revision, null, remember: true);
      final paused = await open(approve);
      expect(paused.unlocked, isFalse);
      expect(attempts, [_key]);
      await paused.resumeEncryption(paused.revision);
      expect(paused.fingerprint, fingerprint);
      expect(paused.remembered, isTrue);
      expect(attempts, [_key, _key]);
      await paused.configure(paused.revision, null);
      await paused.configure(paused.revision, 'new phrase');
      expect(attempts, [_key, _key, _key]);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'Legacy dialog uses the same peer preference before and after pausing',
    () async {
      const legacy = 'maxim_dm_v1_42_chat_88';
      const storage = FlutterSecureStorage();
      FlutterSecureStorage.setMockInitialValues({});
      final original = DarkChat(binding: () async => legacy);
      addTearDown(original.dispose);
      await original.ready;
      await original.configure(
        original.revision,
        'test phrase',
        remember: true,
      );
      final attempts = <String>[];
      final dark = await open(
        (binding) async {
          attempts.add(binding);
          return false;
        },
        binding:
            () async => await storage.containsKey(key: legacy) ? legacy : _key,
        preference: (binding) async => _key,
      );
      expect(dark.protectionBinding, _key);
      await dark.configure(dark.revision, null, remember: true);
      expect(dark.protectionBinding, _key);
      await expectLater(
        dark.resumeEncryption(dark.revision),
        throwsA(isA<DarkResumeCancelled>()),
      );
      expect(attempts, [_key]);
      expect(dark.canResume, isTrue);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'A per-chat preference guards the toggle and the settings dialog',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final device = _Device();
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWith(_Session.new),
          maxClientProvider.overrideWithValue(_Client()),
          messagesRepositoryProvider.overrideWith((_) async => _Messages()),
          deviceAuthProvider.overrideWithValue(device),
        ],
      );
      addTearDown(container.dispose);
      await container.read(secureStorageProvider).writeMyUserId(42);
      final dark = container.read(darkChatProvider(77));
      await dark.ready;
      expect(dark.canResume, isTrue);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: DarkChatBar(
                dark: dark,
                chat: const MaxChat(id: 77, title: 'Test'),
                retry: () {},
              ),
            ),
          ),
        ),
      );

      Future<void> press(String label) async {
        final control = find.text(label);
        await tester.ensureVisible(control);
        await tester.tap(control);
        await tester.pumpAndSettle();
      }

      await press('Шифрование выключено');
      await press('Подтверждение в этом чате');
      await press('Всегда подтверждать');
      final policy = container.read(deviceProtectionProvider);
      expect(policy.overrideFor(_key), isTrue);
      expect(policy.confirmResume, isFalse);
      expect(device.prompts, 1);
      device.result = DeviceAuthResult.canceled;
      await press('Включить с сохранённым паролем');
      expect(find.text('Пароль чата'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Забыть пароль'), findsNothing);
      expect(find.text('Новый пароль'), findsNothing);
      await press('Отмена');
      await press('Шифрование выключено');
      await press('Забыть пароль');
      expect(device.prompts, 3);
      expect(dark.canResume, isTrue);
      expect(find.text('Пароль чата'), findsNothing);
      expect(find.text('Не удалось применить настройки.'), findsNothing);
      await press('Отмена');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(device.prompts, 4);
      expect(find.text('Пароль чата'), findsOneWidget);
      await press('Отмена');
      expect(find.text('Шифрование выключено'), findsOneWidget);
      device.result = DeviceAuthResult.unavailable;
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(device.prompts, 5);
      expect(find.text(policy.error!), findsOneWidget);
      expect(find.text('Пароль чата'), findsOneWidget);
      await press('Отмена');
      expect(dark.canResume, isTrue);
      expect(audit.reads, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
