import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/contact.dart';
import 'package:maxim_messenger/data/repositories/contacts_repository.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/contacts_screen.dart';

class _Client implements MaxClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Repo implements ContactsRepository {
  @override
  final client = _Client();
  final searches = <String>[];
  final writes = <Object>[];
  final people = [
    const MaxContact(id: 7, name: 'Даша Белова', savedInMax: true),
  ];
  Completer<List<MaxContact>>? pending;
  bool lostAck = false;

  @override
  Future<List<MaxContact>> listLocal() async => [...people];

  @override
  Future<List<MaxContact>> searchPeople(String query) async {
    searches.add(query);
    if (pending != null) return pending!.future;
    return [people.first, const MaxContact(id: 15, name: 'Даша Белова')];
  }

  @override
  Future<MaxContact> addContact(int contactId) async {
    writes.add(contactId);
    if (lostAck) throw const ContactWriteUnconfirmed();
    people.add(
      MaxContact(id: contactId, name: 'Даша Белова', savedInMax: true),
    );
    return people.last;
  }

  @override
  Future<MaxContact> createContact({
    required String phone,
    required String firstName,
    String lastName = '',
  }) async {
    writes.add((phone, firstName, lastName));
    people.add(
      MaxContact(
        id: 81,
        name: '$firstName $lastName',
        phone: phone,
        savedInMax: true,
      ),
    );
    return people.last;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Repo> _show(
  WidgetTester tester, {
  String query = '',
  bool search = false,
}) async {
  final repo = _Repo();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [contactsRepositoryProvider.overrideWith((_) async => repo)],
      child: MaterialApp(
        home: ContactsScreen(initialQuery: query, searchOnOpen: search),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  testWidgets(
    'Name search is explicit, preserves namesakes and confirms only the chosen id',
    (tester) async {
      final repo = await _show(tester, query: 'Даша');
      expect(find.text('Даша Белова'), findsOneWidget);
      expect(find.text('Искать в телефоне'), findsOneWidget);
      expect(repo.searches, isEmpty);
      await tester.tap(find.text('Найти человека в MAX'));
      await tester.pumpAndSettle();
      expect(repo.searches, ['Даша']);
      expect(find.text('Даша Белова'), findsNWidgets(2));
      expect(find.byTooltip('Добавить в MAX'), findsOneWidget);
      await tester.tap(find.byTooltip('Добавить в MAX'));
      await tester.pumpAndSettle();
      expect(repo.writes, isEmpty);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Отмена'),
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.writes, isEmpty);
      await tester.tap(find.byTooltip('Добавить в MAX'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить в MAX'));
      await tester.pumpAndSettle();
      expect(repo.writes, [15]);
      expect(find.text('Контакт сохранён в MAX'), findsOneWidget);
      expect(find.byTooltip('Добавить в MAX'), findsNothing);
      expect(find.text('Даша Белова'), findsNWidgets(2));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Contacts plus can create a named contact and normalizes the number',
    (tester) async {
      final repo = await _show(tester);
      await tester.tap(find.byTooltip('Добавить контакт'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Создать контакт в MAX'));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(3));
      await tester.enterText(fields.at(0), ' Мария ');
      await tester.enterText(fields.at(1), ' Примерова ');
      await tester.enterText(fields.at(2), '8 000');
      await tester.pump();
      final save = find.widgetWithText(FilledButton, 'Сохранить в MAX');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(fields.at(2), '8 (000) 000-00-11');
      await tester.pump();
      expect(repo.writes, isEmpty);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(repo.writes, [('+70000000011', 'Мария', 'Примерова')]);
      expect(find.text('Мария Примерова'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  testWidgets('A missing write confirmation never shows success or retries', (
    tester,
  ) async {
    final repo = await _show(tester, query: 'Даша', search: true);
    expect(repo.searches, ['Даша']);
    repo.lostAck = true;
    await tester.tap(find.byTooltip('Добавить в MAX'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить в MAX'));
    await tester.pumpAndSettle();
    expect(find.textContaining('не подтвердил сохранение'), findsOneWidget);
    expect(find.text('Контакт сохранён в MAX'), findsNothing);
    expect(repo.writes, [15]);
  });

  testWidgets(
    'Empty remote results keep account matches and offer a phone search',
    (tester) async {
      final repo = await _show(tester, query: 'Даша');
      repo.pending = Completer<List<MaxContact>>()..complete([]);
      await tester.tap(find.text('Найти человека в MAX'));
      await tester.pumpAndSettle();
      expect(find.text('Даша Белова'), findsOneWidget);
      expect(find.textContaining('совпадений нет'), findsNothing);
      await tester.tap(find.text('Найти по номеру'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        tester.widget<TextFormField>(find.byType(TextFormField)).initialValue,
        isEmpty,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Отмена'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Даша Белова'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Нина');
      await tester.pump();
      await tester.tap(find.text('Найти человека в MAX'));
      await tester.pumpAndSettle();
      expect(find.textContaining('совпадений нет'), findsOneWidget);
      expect(find.text('Найти по номеру'), findsOneWidget);
      expect(repo.searches, ['Даша', 'Нина']);
      expect(repo.writes, isEmpty);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  testWidgets('A slow directory response cannot replace the next query', (
    tester,
  ) async {
    final repo = await _show(tester, query: 'Даша');
    repo.pending = Completer<List<MaxContact>>();
    await tester.tap(find.text('Найти человека в MAX'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Нина');
    await tester.pump();
    repo.pending!.complete([const MaxContact(id: 89, name: 'Даша Тест')]);
    await tester.pumpAndSettle();
    expect(find.text('Даша Тест'), findsNothing);
    expect(repo.searches, ['Даша']);
    expect(find.text('Нина'), findsOneWidget);
    expect(repo.writes, isEmpty);
  });
}
