import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/app.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';

void main() {
  for (final previous in [null, '1']) {
    testWidgets(
      'Signed-out startup goes directly to login on ${previous == null ? "a clean install" : "upgrade"}',
      (tester) async {
        const oldKey = 'maxim_notice_seen';
        FlutterSecureStorage.setMockInitialValues({
          if (previous != null) oldKey: previous,
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize =
            defaultTargetPlatform == TargetPlatform.windows
                ? const Size(1080, 740)
                : const Size(360, 660);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(const MaximApp());
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(find.byKey(const ValueKey('dialCountry')), findsOneWidget);
        expect(find.byKey(const ValueKey('phone')), findsOneWidget);
        expect(find.byKey(const ValueKey('dismissNotice')), findsNothing);
        expect(find.byKey(const ValueKey('acceptTerms')), findsNothing);
        expect(await const FlutterSecureStorage().read(key: oldKey), previous);
        expect(tester.takeException(), isNull);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.windows,
      }),
    );
  }
}
