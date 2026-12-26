import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/max/max_client.dart';
import 'mobile_link.dart';
import 'providers.dart';

/// Стрим состояния транспортного соединения. UI подписывается на него,
/// чтобы рисовать баннер «нет связи»/«переподключаемся».
///
/// `connectionState` в [MaxClient] — broadcast-стрим, который эмитит только
/// изменения. Чтобы первый билд получил текущее значение, склеиваем его с
/// синхронным значением [MaxClient.currentState].
final connectionStateProvider = StreamProvider<MaxConnectionState>((ref) {
  final client = ref.watch(maxClientProvider);
  final controller = StreamController<MaxConnectionState>();
  controller.add(client.currentState);
  final sub = client.connectionState.listen(
    controller.add,
    onError: controller.addError,
  );
  ref.onDispose(() {
    sub.cancel();
    controller.close();
  });
  return controller.stream;
});

/// Refresh fetches history over an authenticated connection. The transport
/// handles reconnection itself, including while Android reports a lost link.
final canRefreshChatsProvider = Provider<bool>((ref) {
  final state = ref.watch(connectionStateProvider).valueOrNull;
  final link = ref.watch(mobileLinkProvider).valueOrNull;
  return state == MaxConnectionState.connected &&
      link != MobileLink.lost &&
      link != MobileLink.blocked;
});
