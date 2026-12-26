import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/state/mobile_link.dart';

void main() {
  testWidgets(
    'Network handover coalesces route changes and expires stale offline hints',
    (tester) async {
      final events = StreamController<String>(sync: true);
      final seen = <MobileLink>[];
      final sub = linkEvents(events.stream).listen(seen.add);
      events.add('lost');
      await tester.pump(const Duration(milliseconds: 100));
      events.add('available');
      await tester.pump(const Duration(milliseconds: 500));
      expect(seen, [MobileLink.available]);
      events.add('blocked');
      await tester.pump(const Duration(seconds: 1));
      expect(seen.last, MobileLink.blocked);
      await tester.pump(const Duration(seconds: 45));
      expect(seen.last, MobileLink.unknown);
      events.add('lost');
      unawaited(sub.cancel());
      await tester.pump();
      expect(events.hasListener, isFalse);
      unawaited(events.close());
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));
      expect(seen, hasLength(3));
    },
  );
  testWidgets('Failure of native listener falls back to socket checks', (
    tester,
  ) async {
    final events = StreamController<String>(sync: true);
    final seen = <MobileLink>[];
    final sub = linkEvents(events.stream).listen(seen.add);
    events.add('blocked');
    await tester.pump(const Duration(seconds: 1));
    events.addError(StateError('detached'));
    await tester.pump();
    expect(seen, [MobileLink.blocked, MobileLink.unknown]);
    unawaited(sub.cancel());
    await tester.pump();
    expect(events.hasListener, isFalse);
    unawaited(events.close());
    await tester.pump();
  });
}
