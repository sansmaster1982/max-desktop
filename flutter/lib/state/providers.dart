import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logger/logger.dart';

import '../data/local/database.dart';
import '../data/local/secure_storage.dart';
import '../data/max/device_profile.dart';
import '../data/max/max_client.dart';
import '../data/repositories/auth_repository.dart';
import '../data/repositories/chats_repository.dart';
import '../data/repositories/contacts_repository.dart';
import '../data/repositories/media_repository.dart';
import '../data/repositories/messages_repository.dart';
import '../data/repositories/upload_repository.dart';
import 'device_protection.dart';
import 'mobile_link.dart';
import 'windows_alerts.dart';
import '../ui/widgets/android_alerts_tile.dart';

// Ошибки сетевых библиотек и SQLite могут содержать адреса файлов и сообщения.
final loggerProvider = Provider<Logger>((ref) => Logger(level: Level.off));

final secureStorageProvider = Provider<SecureStorage>((ref) {
  return SecureStorage();
});

final appDatabaseProvider = FutureProvider<AppDatabase>((ref) {
  final id = ref.watch(maxClientProvider).myProfileId;
  if (id == null) throw StateError('Нет подтверждённого профиля');
  final opening = AppDatabase.instance(accountId: id);
  ref.onDispose(() async {
    try {
      await (await opening).close();
    } catch (_) {
      // Открытие могло завершиться ошибкой, которую уже получил провайдер.
    }
  });
  return opening;
});

final maxClientProvider = Provider<MaxClient>((ref) {
  final logger = ref.watch(loggerProvider);
  final storage = ref.watch(secureStorageProvider);
  final client = MaxClient(
    logger: logger,
    deviceIdLoader: storage.readOrCreateDeviceId,
    userAgentLoader: DeviceProfile.userAgent,
  );
  // Track the entire session, including restore before the first chat screen.
  final lifecycle = AppLifecycleListener(
    onPause: () => client.setForeground(false),
    onResume: () {
      client.setForeground(true);
      if (Platform.isAndroid) unawaited(clearBackgroundAlert());
      if (Platform.isWindows) unawaited(clearWindowsAlert());
    },
  );
  final phase = WidgetsBinding.instance.lifecycleState;
  if (phase == AppLifecycleState.paused || phase == AppLifecycleState.hidden) {
    client.setForeground(false);
  } else if (Platform.isAndroid) {
    unawaited(clearBackgroundAlert());
  }
  ref.listen(mobileLinkProvider, (previous, current) {
    final link = current.valueOrNull;
    if (link == null) return;
    if (link == MobileLink.available && previous?.valueOrNull == null) return;
    client.networkChanged(
      available: link == MobileLink.available || link == MobileLink.unknown,
    );
  }, fireImmediately: true);
  ref.onDispose(() {
    lifecycle.dispose();
    if (Platform.isAndroid) unawaited(clearBackgroundAlert());
    if (Platform.isWindows) unawaited(clearWindowsAlert());
    client.close();
  });
  return client;
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    desktop: Platform.isWindows,
    client: ref.watch(maxClientProvider),
    storage: ref.watch(secureStorageProvider),
  );
});

final uploadRepositoryProvider = FutureProvider<UploadRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final repo = UploadRepository(
    client: ref.watch(maxClientProvider),
    db: db,
    logger: ref.watch(loggerProvider),
  );
  ref.onDispose(repo.close);
  return repo;
});

final messagesRepositoryProvider = FutureProvider<MessagesRepository>((
  ref,
) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final uploader = await ref.watch(uploadRepositoryProvider.future);
  final client = ref.watch(maxClientProvider);
  final owner = client.myProfileId;
  if (Platform.isWindows) {
    // Restore the preference before the first push. Toggling it must not
    // recreate the repository or restart message subscriptions.
    ref.listen(windowsAlertsProvider, (previous, enabled) {
      if (!enabled) unawaited(clearWindowsAlert());
    });
    ref.listen(deviceProtectionProvider.select((p) => p.appLock), (_, enabled) {
      if (enabled) unawaited(clearWindowsAlert());
    });
    if (owner != null) {
      ref.listen(windowsNotificationsProvider(owner), (previous, next) {
        if (!next.banner || !next.showText) unawaited(clearWindowsAlert());
      });
    }
  }
  final repo = MessagesRepository(
    onNewMessage: Platform.isWindows ? null : notifyBackgroundMessage,
    wantsDesktopPreview:
        (id) =>
            owner == id &&
            windowsInBackground &&
            !ref.read(deviceProtectionProvider).appLock &&
            ref.read(windowsNotificationsProvider(id)).showText,
    onDesktopMessage:
        Platform.isWindows
            ? (id, preview) async {
              if (id != owner || client.myProfileId != owner) return;
              await signalWindowsMessage(
                enabled: ref.read(windowsAlertsProvider),
                options: ref.read(windowsNotificationsProvider(id)),
                preview:
                    ref.read(deviceProtectionProvider).appLock ? null : preview,
              );
            }
            : null,
    client: client,
    db: db,
    storage: ref.watch(secureStorageProvider),
    uploader: uploader,
    logger: ref.watch(loggerProvider),
  );
  ref.onDispose(repo.stop);
  final lifecycle = AppLifecycleListener(onResume: repo.resumeLoginHistory);
  ref.onDispose(lifecycle.dispose);
  ref.listen(mobileLinkProvider, (_, next) {
    final link = next.valueOrNull;
    if (link == MobileLink.available || link == MobileLink.unknown) {
      repo.resumeLoginHistory();
    }
  });
  await repo.start(restoreHistory: true, syncArchive: true);
  return repo;
});

final chatsRepositoryProvider = FutureProvider<ChatsRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return ChatsRepository(client: ref.watch(maxClientProvider), db: db);
});

final contactsRepositoryProvider = FutureProvider<ContactsRepository>((
  ref,
) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return ContactsRepository(client: ref.watch(maxClientProvider), db: db);
});

final mediaRepositoryProvider = FutureProvider<MediaRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return MediaRepository(
    client: ref.watch(maxClientProvider),
    db: db,
    logger: ref.watch(loggerProvider),
  );
});
