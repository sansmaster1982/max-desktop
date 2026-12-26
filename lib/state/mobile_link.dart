import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum MobileLink { available, lost, blocked, unknown }

/// Changes arrive in bursts on handover. Never let a missed Android event
/// permanently disable the client's normal socket recovery.
Stream<MobileLink> linkEvents(Stream<dynamic> events) {
  late final StreamController<MobileLink> output;
  StreamSubscription<dynamic>? sub;
  Timer? debounce;
  Timer? expiry;
  void cancelTimers() {
    debounce?.cancel();
    expiry?.cancel();
  }

  void reset() {
    cancelTimers();
    if (!output.isClosed) output.add(MobileLink.unknown);
  }

  output = StreamController<MobileLink>(
    onListen: () {
      sub = events.listen(
        (value) {
          final hint = switch (value) {
            'available' => MobileLink.available,
            'lost' => MobileLink.lost,
            'blocked' => MobileLink.blocked,
            _ => null,
          };
          if (hint == null) return;
          debounce?.cancel();
          debounce = Timer(const Duration(milliseconds: 350), () {
            expiry?.cancel();
            output.add(hint);
            if (hint != MobileLink.available) {
              expiry = Timer(const Duration(seconds: 45), reset);
            }
          });
        },
        onError: (Object _) => reset(),
        onDone: () {
          reset();
          output.close();
        },
      );
    },
    onCancel: () async {
      cancelTimers();
      await sub?.cancel();
    },
  );
  return output.stream;
}

final mobileLinkProvider = StreamProvider<MobileLink>((ref) {
  if (!Platform.isAndroid) return const Stream.empty();
  return linkEvents(
    const EventChannel('maxim/network').receiveBroadcastStream(),
  );
});
