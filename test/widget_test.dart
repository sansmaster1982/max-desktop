import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/screens/login_screen.dart';

void main() {
  testWidgets('LoginScreen rendered', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginScreen())),
    );
    expect(find.text('Вход в MAXIM'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('По токену'));
    await tester.pumpAndSettle();
    final tokenField = find.byKey(const ValueKey('webToken'));
    expect(tester.widget<TextField>(tokenField).obscureText, isTrue);
    await tester.enterText(tokenField, 'example');
    await tester.tap(find.text('По номеру'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('По токену'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(tokenField).controller!.text, isEmpty);
  });
}
