import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/widgets/phonebook_lookup.dart';

const _channel = MethodChannel('maxim/phonebook');
const _guest = {'name': 'Анна', 'number': '8 (000) 000-00-01'};

void main() {
  final calls = <MethodCall>[];
  final selections = <(String, String)>[];
  late Future<Object?> Function(MethodCall) reply;

  Future<void> onMobile(
    WidgetTester tester,
    TargetPlatform platform,
    Future<void> Function() run,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    final messenger = tester.binding.defaultBinaryMessenger;
    calls.clear();
    selections.clear();
    messenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call);
      return reply(call);
    });
    try {
      await run();
    } finally {
      messenger.setMockMethodCallHandler(_channel, null);
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<void> render(
    WidgetTester tester, {
    String query = 'Анна',
    Set<String> known = const {},
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhonebookMatches(
            query: query,
            knownPhones: known,
            onPick: (name, number) => selections.add((name, number)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Android preview is silent and a tap only prefills one number', (
    tester,
  ) async {
    await onMobile(tester, TargetPlatform.android, () async {
      reply =
          (_) async => [
            _guest,
            {'name': ' Анна ', 'number': '+70000000001'},
            {'name': 'Анна в MAX', 'number': '+7 (000) 000-00-02'},
            {'name': 'Неполный номер', 'number': '123'},
          ];
      await render(tester, known: {'8 000 000 00 02'});
      expect(calls.single.method, 'lookup');
      expect(calls.single.arguments, {
        'query': 'Анна',
        'phone': false,
        'silent': true,
      });
      expect(find.text('Анна'), findsOneWidget);
      expect(find.text('Анна в MAX'), findsNothing);
      expect(find.text('Неполный номер'), findsNothing);
      expect(
        find.textContaining('Выберите номер для подстановки'),
        findsOneWidget,
      );
      expect(find.byType(PhonebookLookup), findsNothing);
      expect(selections, isEmpty);
      await tester.tap(find.text('+70000000001'));
      await tester.pumpAndSettle();
      expect(selections, [('Анна', '+70000000001')]);
      await render(tester, known: {'+70000000001', '+70000000002'});
      expect(find.text('Контакты телефона'), findsNothing);
      expect(calls, hasLength(1));
    });
  });

  testWidgets('iOS asks only through a separate manual button', (tester) async {
    await onMobile(tester, TargetPlatform.iOS, () async {
      reply = (call) async {
        if (call.arguments['silent'] == true) {
          throw PlatformException(code: 'permission');
        }
        return [_guest];
      };
      await render(tester);
      expect(calls.single.arguments['silent'], true);
      expect(find.text('Контакты телефона'), findsNothing);
      expect(find.text('Искать в телефоне'), findsOneWidget);
      await tester.tap(find.text('Искать в телефоне'));
      await tester.pumpAndSettle();
      expect(calls.last.arguments, {'query': 'Анна', 'phone': false});
      expect(selections, isEmpty);
      await tester.tap(find.text('Анна'));
      await tester.pumpAndSettle();
      expect(selections, [('Анна', '+70000000001')]);
      expect(calls, hasLength(2));
    });
  });

  testWidgets('Three inline entries, further numbers in the existing picker', (
    tester,
  ) async {
    await onMobile(tester, TargetPlatform.iOS, () async {
      reply =
          (_) async => [
            _guest,
            for (var i = 2; i <= 5; i++)
              {'name': 'Анна $i', 'number': '+7000000000$i'},
          ];
      await render(tester, known: {'+70000000001'});
      expect(find.text('Анна'), findsNothing);
      expect(find.text('Анна 2'), findsOneWidget);
      expect(find.text('Анна 4'), findsOneWidget);
      expect(find.text('Анна 5'), findsNothing);
      await tester.tap(find.text('Искать в телефоне'));
      await tester.pumpAndSettle();
      expect(find.text('Анна'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, -240));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Анна 5'));
      await tester.pumpAndSettle();
      expect(selections, [('Анна 5', '+70000000005')]);
    });
  });

  testWidgets('Stale local matches never replace a later query', (
    tester,
  ) async {
    await onMobile(tester, TargetPlatform.android, () async {
      final first = Completer<Object?>();
      reply =
          (call) async =>
              call.arguments['query'] == 'Анна'
                  ? first.future
                  : [
                    {'name': 'Ольга', 'number': '+70000000002'},
                  ];
      await render(tester);
      await render(tester, query: 'Ольга');
      first.complete([_guest]);
      await tester.pumpAndSettle();
      expect(find.text('Ольга'), findsOneWidget);
      expect(find.text('Анна'), findsNothing);
      await render(tester, query: '8 000 000 00 03');
      expect(find.text('Контакты телефона'), findsNothing);
      expect(calls, hasLength(2));
      expect(selections, isEmpty);
    });
  });
}
