import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/max_client.dart';
import '../../state/chats_controller.dart';
import '../../state/connection_controller.dart';
import '../../state/mobile_link.dart';
import '../../state/providers.dart';

String? profileCheckCode(int? id) {
  if (id == null || id <= 0) return null;
  final digest = sha256.convert(utf8.encode('maxim-profile-v1/$id'));
  return digest.toString().substring(0, 10).toUpperCase();
}

final _counts = FutureProvider.autoDispose
    .family<({int visible, int hidden}), int>((ref, owner) async {
      ref.watch(chatsListProvider);
      final client = ref.watch(maxClientProvider);
      final db = await ref.watch(appDatabaseProvider.future);
      if (client.myProfileId != owner) {
        throw StateError(uiText("Профиль изменился"));
      }
      return db.chatCounts();
    });

String accountConnectionStatus(WidgetRef ref) {
  final state = ref.watch(connectionStateProvider).valueOrNull;
  return switch (ref.watch(mobileLinkProvider).valueOrNull) {
    MobileLink.lost => uiText("Ожидание сети"),
    MobileLink.blocked => uiText("Android ограничил доступ к сети"),
    _ => switch (state) {
      MaxConnectionState.connected => uiText("На связи"),
      MaxConnectionState.connecting => uiText("Подключение…"),
      MaxConnectionState.reconnecting => uiText("Переподключение…"),
      MaxConnectionState.loginPaused => uiText("Повтор входа приостановлен"),
      _ => uiText("Нет связи"),
    },
  };
}

String? maskedAccountPhone(MaxClient client) {
  final id = client.myProfileId;
  final phone = client.maskedPhone;
  return id != null &&
          id > 0 &&
          phone != null &&
          RegExp(r'^•••• [0-9]{4}$').hasMatch(phone)
      ? phone
      : null;
}

class AccountCard extends ConsumerWidget {
  const AccountCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = accountConnectionStatus(ref);
    final client = ref.watch(maxClientProvider);
    final id = client.myProfileId;
    final code = profileCheckCode(id);
    final phone = maskedAccountPhone(client);
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  phone != null
                      ? uiText("Аккаунт  {0}", [phone])
                      : uiText("Аккаунт"),
                  style: theme.textTheme.titleMedium,
                ),
                Text(status, style: secondary),
              ],
            ),
            const SizedBox(height: 6),
            if (code == null || id == null)
              Text(uiText("Профиль не подтверждён"))
            else ...[
              Text(
                uiText("Код сверки  {0}", [code]),
                style: theme.textTheme.titleSmall,
              ),
              Text(
                uiText("У одного аккаунта на телефоне и ПК код совпадает."),
                style: secondary,
              ),
              const SizedBox(height: 8),
              Text(
                ref
                    .watch(_counts(id))
                    .when(
                      data:
                          (n) => uiText(
                            "Загружено чатов — {0}. Из них скрыто сервером — {1}.",
                            [n.visible + n.hidden, n.hidden],
                          ),
                      loading: () => uiText("Подсчёт чатов…"),
                      error: (_, _) => uiText("Не удалось подсчитать чаты"),
                    ),
              ),
              const SizedBox(height: 6),
              Semantics(
                container: true,
                child: Text(
                  uiText(
                    "Сеть {0} · Обрывов за сеанс — {1}\nЗапросов входа — {2}{3}",
                    [
                      client.transportName,
                      client.reconnectCount,
                      client.loginCount,
                      client.lastDisconnectReason == null
                          ? ''
                          : uiText("\nПоследний обрыв — {0}", [
                            client.lastDisconnectReason,
                          ]),
                    ],
                  ),
                  style: secondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
