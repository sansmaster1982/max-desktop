import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/max/max_client.dart';
import '../../l10n/strings.dart';
import '../../state/chats_controller.dart';
import '../../state/ordinary_call.dart';
import '../../state/providers.dart';

/// Lives above both desktop layouts, so changing the window width never
/// creates a new subscription or replays an invitation.
class WindowsIncomingCalls extends ConsumerStatefulWidget {
  const WindowsIncomingCalls({required this.child, super.key});
  final Widget child;

  @override
  ConsumerState<WindowsIncomingCalls> createState() =>
      _WindowsIncomingCallsState();
}

class _WindowsIncomingCallsState extends ConsumerState<WindowsIncomingCalls> {
  MaxClient? _source;
  StreamSubscription<IncomingCallNotice>? _subscription;
  DialogRoute<IncomingCallAction>? _prompt;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      final client = ref.watch(maxClientProvider);
      if (!identical(_source, client)) {
        unawaited(_subscription?.cancel());
        _source = client;
        _subscription = client.incomingCalls.listen((notice) {
          unawaited(_present(client, notice));
        });
      }
    }
    return widget.child;
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    final route = _prompt;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    super.dispose();
  }

  bool _current(MaxClient client, IncomingCallNotice notice) =>
      mounted &&
      identical(client, ref.read(maxClientProvider)) &&
      notice.isCurrentFor(client);

  String? _caller(IncomingCallNotice notice) {
    // Only a matching local direct chat can supply a display name. The
    // invitation itself cannot supply a trusted name or override a hidden row.
    final rows = ref.read(chatsListProvider).valueOrNull;
    if (rows != null) {
      for (final row in rows) {
        final matchesPeer = row.peerUserId == notice.callerId;
        if (matchesPeer && (row.isHidden || row.isArchived || row.isMuted)) {
          return null;
        }
        if ((row.serverChatId ?? row.id) != notice.chatId) continue;
        if (!matchesPeer || row.isGroup || row.isChannel || row.isSaved) {
          return null;
        }
        final name = row.title?.trim();
        if (name != null && name.isNotEmpty && name.length <= 256) return name;
      }
    }
    return uiText("Контакт {0}", [notice.callerId]);
  }

  Future<void> _present(MaxClient client, IncomingCallNotice notice) async {
    if (!_current(client, notice) || _prompt != null || ordinaryCallBusy) {
      return;
    }
    final caller = _caller(notice);
    if (caller == null) return;
    final route = DialogRoute<IncomingCallAction>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            scrollable: true,
            icon: Icon(
              notice.video
                  ? Icons.videocam_outlined
                  : Icons.phone_in_talk_outlined,
            ),
            title: Text(
              notice.video
                  ? uiText('Входящий видеозвонок MAX')
                  : uiText('Входящий аудиозвонок MAX'),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(caller, style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 12),
                Text(uiText('Обычный звонок без защиты Dark Message.')),
                const SizedBox(height: 8),
                Text(
                  uiText(
                    'Для ответа или отклонения MAXIM загрузит модуль звонков MAX. Если закрыть окно, ответ не отправится.',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  notice.video
                      ? uiText(
                        'При ответе включится микрофон. Камера включится только при ответе с видео.',
                      )
                      : uiText('При ответе включится микрофон.'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(uiText('Закрыть')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, IncomingCallAction.decline),
                child: Text(
                  uiText('Отклонить'),
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ),
              if (notice.video)
                FilledButton.tonal(
                  onPressed: () => Navigator.pop(ctx, IncomingCallAction.video),
                  child: Text(uiText('Ответить с видео')),
                ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, IncomingCallAction.audio),
                child: Text(uiText('Ответить голосом')),
              ),
            ],
          ),
    );
    _prompt = route;
    // The 137 DTO has no expiry. Retire the local prompt after a minute,
    // without declaring a missed call or sending an automatic decline.
    final expiry = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (timer.tick < 120 && _current(client, notice) && !ordinaryCallBusy) {
        return;
      }
      timer.cancel();
      if (route.isActive) route.navigator?.removeRoute(route);
    });
    try {
      final action = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(route);
      if (action == null ||
          !_current(client, notice) ||
          _caller(notice) == null) {
        return;
      }
      final result = await respondToIncomingCall(
        client: client,
        notice: notice,
        action: action,
        title: caller,
      );
      if (mounted && _current(client, notice)) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(result)));
      }
    } finally {
      expiry.cancel();
      if (identical(_prompt, route)) _prompt = null;
    }
  }
}
