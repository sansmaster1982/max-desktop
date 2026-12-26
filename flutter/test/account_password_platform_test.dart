import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/ui/screens/account_password_screen.dart';

import 'password_test_login.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final narrow in [false, true]) {
      testWidgets(
        '$platform empty options allow mobile setup only on request. Small screen $narrow',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize =
              narrow ? const Size(320, 568) : const Size(390, 844);
          addTearDown(t.view.resetDevicePixelRatio);
          addTearDown(t.view.resetPhysicalSize);
          final login = await passwordTestLogin(
            platform == TargetPlatform.iOS ? 'IOS' : 'ANDROID',
          );
          final ops = <int>[];
          final flow = AccountPasswordFlow(
            owner: () => 42,
            session: () => login,
            request: (session, op, body) async {
              expect(session, same(login));
              expect(body, isEmpty);
              ops.add(op);
              final data =
                  op == 104
                      ? <String, Object>{'password': <String, Object>{}}
                      : <String, Object>{
                        'profile': {
                          'contact': {'id': 42},
                          'profileOptions': <int>[],
                        },
                      };
              return MaxFrame(
                cmd: 1,
                seq: ops.length,
                opcode: op,
                body: MaxCodec.frame(
                  seq: ops.length,
                  opcode: op,
                  payload: data,
                ).sublist(10),
                decoded: null,
              );
            },
          );
          await t.pumpWidget(
            ProviderScope(
              overrides: [accountPasswordFlowProvider.overrideWithValue(flow)],
              child: MaterialApp(
                theme: ThemeData(
                  platform: platform,
                  brightness: narrow ? Brightness.dark : Brightness.light,
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    textScaler: TextScaler.linear(narrow ? 1.6 : 1),
                  ),
                  child: const AccountPasswordScreen(maskedPhone: '•••• 0000'),
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.text('Пароль не установлен'), findsOneWidget);
          expect(find.text('Текущий пароль'), findsNothing);
          expect(find.text('У меня есть пароль'), findsNothing);
          expect(find.byType(TextField), findsNothing);
          final setup = find.text('Установить пароль');
          await t.ensureVisible(setup);
          await t.pumpAndSettle();
          await t.tap(setup);
          await t.pumpAndSettle();
          expect(find.byType(TextField), findsNWidgets(3));
          expect(find.text('Текущий пароль'), findsNothing);
          await t.enterText(find.byType(TextField).first, 'Local0!');
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(find.byType(TextField), findsNothing);
          expect(ops, [104, 16]);
          expect(find.text('Пароль не установлен'), findsOneWidget);
          expect(t.takeException(), isNull);
        },
      );
      testWidgets(
        '$platform WEB opens MAX without data, refreshes once on return. Small screen $narrow',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize =
              narrow ? const Size(320, 568) : const Size(390, 844);
          addTearDown(t.view.resetDevicePixelRatio);
          addTearDown(t.view.resetPhysicalSize);
          final login = await passwordTestLogin('WEB');
          final ops = <int>[];
          final validReads = <bool>[];
          var installed = false;
          var opened = 0;
          const channel = MethodChannel('one.maxim/official_app');
          final messenger = t.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'openOfficialMax');
            expect(call.arguments, isNull);
            opened++;
            return installed;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          final flow = AccountPasswordFlow(
            owner: () => 42,
            session: () => login,
            request: (session, op, body) async {
              validReads.add(
                identical(session, login) &&
                    body.isEmpty &&
                    (op == 104 || op == 16),
              );
              ops.add(op);
              return MaxFrame(
                cmd: 1,
                seq: ops.length,
                opcode: op,
                body: Uint8List(0),
                decoded:
                    op == 104
                        ? {}
                        : {
                          'profile': {
                            'contact': {'id': 42},
                            'profileOptions': <int>[if (opened == 2) 2],
                          },
                        },
              );
            },
          );
          await t.pumpWidget(
            ProviderScope(
              overrides: [accountPasswordFlowProvider.overrideWithValue(flow)],
              child: MaterialApp(
                theme: ThemeData(platform: platform),
                builder:
                    (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        textScaler: TextScaler.linear(narrow ? 1.6 : 1),
                      ),
                      child: child!,
                    ),
                home: const AccountPasswordScreen(),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.text('Пароль не установлен'), findsOneWidget);
          expect(find.text('Установить пароль'), findsNothing);
          expect(find.byType(TextField), findsNothing);
          expect(find.textContaining('В веб-сеансе нельзя'), findsOneWidget);
          expect(
            find.textContaining('привязать почту для восстановления'),
            findsOneWidget,
          );
          final action = find.text('Открыть MAX');
          Future<void> launch() async {
            await t.ensureVisible(action);
            await t.pumpAndSettle();
            await t.tap(action);
            await t.pumpAndSettle();
          }

          await launch();
          expect(find.textContaining('вручную'), findsOneWidget);
          expect(ops, [104, 16]);
          installed = true;
          await launch();
          expect(opened, 2);
          expect(ops, [104, 16]);
          for (var i = 0; i < 2; i++) {
            t.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            await t.pump();
            await t.pumpAndSettle();
          }
          expect(validReads, everyElement(isTrue));
          expect(ops, [104, 16, 104, 16]);
          expect(find.text('Пароль установлен'), findsOneWidget);
          expect(find.text('Изменить пароль'), findsOneWidget);
          expect(find.byType(TextField), findsNothing);
          expect(t.takeException(), isNull);
        },
      );
      testWidgets(
        '$platform missing status, password and email. Small screen $narrow',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize =
              narrow ? const Size(320, 568) : const Size(390, 844);
          addTearDown(t.view.resetDevicePixelRatio);
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetViewInsets);
          final login = Object();
          final ops = <int>[];
          final flow = AccountPasswordFlow(
            owner: () => 42,
            session: () => login,
            request: (session, op, body) async {
              expect(session, same(login));
              expect([104, 16], contains(op));
              expect(body, isEmpty);
              ops.add(op);
              return MaxFrame(
                cmd: 1,
                seq: ops.length,
                opcode: op,
                body: Uint8List(0),
                decoded:
                    op == 104
                        ? {}
                        : {
                          'profile': {
                            'contact': {'id': 42},
                          },
                        },
              );
            },
          );
          await t.pumpWidget(
            ProviderScope(
              overrides: [accountPasswordFlowProvider.overrideWithValue(flow)],
              child: MaterialApp(
                theme: ThemeData(platform: platform),
                builder:
                    (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        textScaler: TextScaler.linear(narrow ? 1.3 : 1),
                      ),
                      child: child!,
                    ),
                home: const AccountPasswordScreen(),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.text('Статус неизвестен'), findsOneWidget);
          expect(find.text('Установить пароль'), findsNothing);
          Future<void> tapLabel(String text) async {
            final name = find.text(text);
            await t.ensureVisible(name);
            await t.pumpAndSettle();
            await t.tap(name);
            await t.pumpAndSettle();
          }

          await tapLabel('Привязать или изменить почту');
          expect(find.text('Электронная почта'), findsOneWidget);
          expect(find.text('Текущий пароль'), findsOneWidget);
          await t.pageBack();
          await t.pumpAndSettle();
          await tapLabel('У меня есть пароль');
          expect(find.text('Статус неизвестен'), findsOneWidget);
          expect(find.text('Вернуться к выбору'), findsOneWidget);
          final fields = find.byType(TextField);
          expect(
            t.widgetList<TextField>(fields).where((f) => f.obscureText).length,
            3,
          );
          t.view.viewInsets = const FakeViewPadding(bottom: 250);
          await t.pumpAndSettle();
          await t.enterText(fields.at(0), 'Synthetic0!');
          await t.enterText(fields.at(1), 'Example1!');
          await t.enterText(fields.at(2), 'Mismatch2!');
          await tapLabel('Изменить пароль');
          expect(find.text('Пароли не совпадают'), findsOneWidget);
          expect(ops, [104, 16]);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
}
