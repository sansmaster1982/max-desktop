import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/contact.dart';
import '../../state/chats_controller.dart';
import '../../state/providers.dart';
import 'chat_screen.dart';
import 'desktop_pane.dart';

// A second tap on the same screen must not create another local dialog.
final _opening = Expando<bool>();

Future<void> openContactChat(
  BuildContext context,
  WidgetRef ref,
  MaxContact contact,
) async {
  if (_opening[context] == true) return;
  _opening[context] = true;
  FocusScope.of(context).unfocus();
  final route = ModalRoute.of(context);
  try {
    if (contact.id <= 0) throw StateError('Invalid contact');
    final chats = await ref.read(chatsRepositoryProvider.future);
    if (!context.mounted ||
        route?.isCurrent != true ||
        !TickerMode.of(context) ||
        !identical(ref.read(chatsRepositoryProvider).valueOrNull, chats)) {
      return;
    }
    final chatId = await chats.localIdForPeer(
      contact.id,
      displayName: contact.name,
    );
    if (!context.mounted ||
        route?.isCurrent != true ||
        !TickerMode.of(context) ||
        !identical(ref.read(chatsRepositoryProvider).valueOrNull, chats)) {
      return;
    }
    final hint = ref.read(dialogPeerHintProvider(chatId));
    if (hint != null && hint != contact.id) {
      throw StateError('Ambiguous contact');
    }
    ref.read(dialogPeerHintProvider(chatId).notifier).state = contact.id;
    final title = contact.name ?? contact.phone;
    final pane = DesktopPane.maybeOf(context);
    if (pane != null) {
      pane.selectChat(chatId, title);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ChatScreen(chatId: chatId, title: title),
      ),
    );
  } catch (_) {
    if (!context.mounted || route?.isCurrent != true) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(uiText("Не удалось определить диалог с этим контактом.")),
      ),
    );
  } finally {
    _opening[context] = null;
  }
}
