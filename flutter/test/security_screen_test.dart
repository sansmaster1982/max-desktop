import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/privacy_settings.dart';
import 'package:maxim_messenger/ui/screens/security_screen.dart';

class _Client extends Fake implements MaxClient {
  @override
  int myProfileId = 10;
  @override
  Object? callSession = Object();
  @override
  MaxConnectionState currentState = MaxConnectionState.connected;
  @override
  Stream<MaxConnectionState> get connectionState => const Stream.empty();
  @override
  Stream<Map<String, Object>> get privacyChanges => const Stream.empty();
  @override
  final privacySettings = <String, Object>{
    'INCOMING_CALL': 'ALL',
    'CHATS_INVITE': 'ALL',
    'SEARCH_BY_PHONE': 'ALL',
    'CONTENT_LEVEL_ACCESS': false,
    'SAFE_MODE': false,
    'FAMILY_PROTECTION': 'OFF',
    'HIDDEN': false,
    'PHONE_NUMBER_PRIVACY': 'CONTACTS',
  };
  final calls = <Map<String, Object>>[];
  bool acknowledge = true;
  @override
  Future<bool> updatePrivacySetting(String key, Object value) async {
    calls.add({key: value});
    if (acknowledge) privacySettings[key] = value;
    return acknowledge;
  }

  @override
  Future<bool> restrictPrivacyToContacts() async {
    final patch = privacyRestrictions(privacySettings)!;
    calls.add(patch);
    if (acknowledge) privacySettings.addAll(patch);
    return acknowledge;
  }
}

void main() {
  Future<void> mount(
    WidgetTester t,
    _Client c, {
    bool? password = true,
    double scale = 1,
  }) async {
    t.view.physicalSize = const Size(360, 820);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        builder:
            (ctx, child) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
        home: SecurityPanel(
          client: c,
          checkPassword: () async {
            if (password == null) throw StateError('sensitive');
            return password;
          },
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, String text) async {
    final label = find.text(text);
    await t.ensureVisible(label);
    await t.pumpAndSettle();
    await t.tap(label);
    await t.pumpAndSettle();
  }

  testWidgets('Opening the MAX privacy menu does not change settings', (
    t,
  ) async {
    final c = _Client();
    await mount(t, c);
    for (final item in [
      'Пароль для входа',
      'Семейная защита',
      'Безопасный режим',
      'Найти меня по номеру',
      'Позвонить',
      'Пригласить в чат',
      'Показывать контент',
      'Видеть статус «в сети»',
      'Видеть мой номер',
    ]) {
      expect(find.text(item), findsOneWidget);
    }
    expect(find.text('Установлен'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Чёрный список'), 160);
    expect(find.text('Чёрный список'), findsOneWidget);
    expect(c.calls, isEmpty);
  });
  for (final pair
      in {
        'INCOMING_CALL': 'Позвонить',
        'CHATS_INVITE': 'Пригласить в чат',
        'SEARCH_BY_PHONE': 'Найти меня по номеру',
      }.entries) {
    testWidgets('${pair.value} offers the same two choices as MAX', (t) async {
      final c = _Client();
      await mount(t, c);
      await press(t, pair.value);
      expect(find.text('Все'), findsOneWidget);
      expect(find.text('Контакты'), findsOneWidget);
      expect(find.text('Никто'), findsNothing);
      await press(t, 'Все');
      expect(c.calls, isEmpty);
      await press(t, pair.value);
      await press(t, 'Контакты');
      expect(c.calls, [
        {pair.key: 'CONTACTS'},
      ]);
      expect(c.privacySettings[pair.key], 'CONTACTS');
    });
  }
  testWidgets('No false success for unconfirmed settings or password', (
    t,
  ) async {
    final c = _Client()..acknowledge = false;
    await mount(t, c, password: null);
    expect(find.text('Нет данных'), findsOneWidget);
    expect(find.text('Не установлен'), findsNothing);
    await press(t, 'Показывать контент');
    await press(t, 'Безопасный');
    expect(c.calls, [
      {'CONTENT_LEVEL_ACCESS': true},
    ]);
    expect(find.text('Не подтверждено'), findsOneWidget);
    expect(find.textContaining('sensitive'), findsNothing);
  });
  testWidgets(
    'Bulk restriction is explicit and preserves stricter permissions',
    (t) async {
      final c = _Client();
      c.privacySettings['INCOMING_CALL'] = 'NOBODY';
      await mount(t, c);
      await press(t, 'Безопасный режим');
      await press(t, 'Отмена');
      expect(c.calls, isEmpty);
      await press(t, 'Безопасный режим');
      await press(t, 'Ограничить доступ');
      expect(c.calls, [
        {
          'SEARCH_BY_PHONE': 'CONTACTS',
          'CHATS_INVITE': 'CONTACTS',
          'CONTENT_LEVEL_ACCESS': true,
        },
      ]);
      expect(c.privacySettings['SAFE_MODE'], false);
      expect(c.privacySettings['INCOMING_CALL'], 'NOBODY');
    },
  );
  testWidgets('Family restrictions and missing details prevent broadening', (
    t,
  ) async {
    final c = _Client();
    c.privacySettings['FAMILY_PROTECTION'] = 'MANAGEABLE';
    await mount(t, c);
    await press(t, 'Позвонить');
    expect(find.text('Все'), findsNothing);
    await press(t, 'Безопасный режим');
    expect(find.text('Ограничить доступ'), findsNothing);
    expect(c.calls, isEmpty);
  });
  testWidgets('A choice opened on a previous login cannot be submitted', (
    t,
  ) async {
    final c = _Client();
    await mount(t, c);
    await press(t, 'Позвонить');
    c.callSession = Object();
    await press(t, 'Контакты');
    expect(c.calls, isEmpty);
  });
  testWidgets('Large type fits the account security screen', (t) async {
    final c = _Client();
    await mount(t, c, scale: 1.7);
    await press(t, 'Безопасный режим');
    expect(t.takeException(), isNull);
    await press(t, 'Отмена');
    expect(t.takeException(), isNull);
  });
}
