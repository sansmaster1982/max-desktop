import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/appearance.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/settings_screen.dart';
import 'package:maxim_messenger/ui/screens/usage_guide_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';
import 'package:maxim_messenger/ui/widgets/max_avatar.dart';

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 73;
  @override
  String get maskedPhone => '•••• 4321';
  @override
  String get transportName => 'TLS';
  @override
  int get reconnectCount => 1;
  @override
  int get loginCount => 2;
  @override
  String? get lastDisconnectReason => null;

  int profileReads = 0;
  int returnedId = 73;
  String name = 'Анна Петрова';
  String? photo;

  @override
  Future<Map<String, dynamic>> currentProfile() async {
    profileReads++;
    return {
      'profile': {
        'contact': {
          'id': returnedId,
          'name': name,
          'phone': '+79990004321',
          'avatarUrl': photo,
        },
      },
    };
  }

  @override
  Future<Map<String, dynamic>> updateProfileName(
    String firstName, {
    String? lastName,
  }) async {
    name = firstName;
    return {
      'contact': {'id': myProfileId, 'firstName': firstName},
    };
  }
}

class _Db extends Fake implements AppDatabase {
  @override
  Future<({int visible, int hidden})> chatCounts() async => (
    visible: 4,
    hidden: 2,
  );
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => [
    const MaxChat(id: 12, title: 'Я', serverChatId: 123, peerUserId: 12),
    const MaxChat(id: 13, title: 'Избранное', serverChatId: 124, isGroup: true),
    const MaxChat(id: 14, title: 'Скрытый', isHidden: true),
    const MaxChat(id: 15, title: 'Из архива', isArchived: true),
    const MaxChat(id: 16, title: 'Семён', peerUserId: 16),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('Last selected theme survives creation of a new app scope', () async {
    final first = ProviderContainer();
    final notifier = first.read(themeModeProvider.notifier);
    expect(first.read(themeModeProvider), ThemeMode.system);
    final saves = [
      notifier.setMode(ThemeMode.light),
      notifier.setMode(ThemeMode.dark),
    ];
    expect(first.read(themeModeProvider), ThemeMode.dark);
    expect(await Future.wait(saves), [true, true]);
    first.dispose();

    final second = ProviderContainer();
    addTearDown(second.dispose);
    second.read(themeModeProvider);
    await Future<void>.delayed(Duration.zero);
    expect(second.read(themeModeProvider), ThemeMode.dark);
  });

  Future<void> mount(
    WidgetTester tester,
    _Client client, {
    bool active = true,
  }) async {
    tester.view.physicalSize = const Size(330, 690);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(client),
          connectionStateProvider.overrideWith(
            (ref) => Stream.value(MaxConnectionState.connected),
          ),
          appDatabaseProvider.overrideWith((ref) async => _Db()),
          chatsListProvider.overrideWith(_Chats.new),
        ],
        child: Consumer(
          builder:
              (context, ref, _) => MaterialApp(
                theme: AppTheme.light(),
                darkTheme: AppTheme.dark(),
                themeMode: ref.watch(themeModeProvider),
                home: TickerMode(
                  enabled: active,
                  child: const SettingsScreen(),
                ),
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Support offers GitHub or copies only configured public addresses',
    (t) async {
      final copied = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await mount(t, _Client());
      final support = find.text('Поддержать проект');
      await t.ensureVisible(support);
      await t.pumpAndSettle();
      await t.tap(support);
      await t.pumpAndSettle();
      expect(find.text('Поддержать проект'), findsOneWidget);
      expect(find.textContaining('добровольный'), findsOneWidget);
      expect(copied, isEmpty);
      const configured = [
        ('BTC', 'Bitcoin', String.fromEnvironment('MAXIM_SUPPORT_BTC')),
        ('ETH', 'Ethereum, ERC-20', String.fromEnvironment('MAXIM_SUPPORT_ETH')),
        ('USDT', 'TRON, TRC-20', String.fromEnvironment('MAXIM_SUPPORT_USDT')),
      ];
      final expected = configured.where((e) => e.$3.trim().isNotEmpty);
      expect(
        find.text('Открыть на GitHub'),
        expected.isEmpty ? findsOneWidget : findsNothing,
      );
      for (final (coin, _, address) in configured) {
        if (address.trim().isEmpty) {
          expect(find.byKey(ValueKey('copy-$coin')), findsNothing);
        }
      }
      for (final (coin, network, address) in expected) {
        final button = find.byKey(ValueKey('copy-$coin'));
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        expect(find.text('$coin · $network'), findsOneWidget);
        expect(find.text(address), findsOneWidget);
        await t.tap(button);
        await t.pumpAndSettle();
        expect(copied.last, address);
      }
      expect(copied, expected.map((e) => e.$3));
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'iOS settings offer the local privacy policy and email support without donations',
    (t) async {
      await mount(t, _Client());
      expect(find.text('Поддержать проект'), findsNothing);
      expect(find.byKey(const ValueKey('supportProject')), findsNothing);
      expect(find.textContaining('Мобильная бета'), findsNothing);
      expect(find.textContaining('1.3.0 • iOS ('), findsOneWidget);
      final policy = find.text('Политика конфиденциальности');
      await t.ensureVisible(policy);
      await t.pumpAndSettle();
      await t.tap(policy);
      await t.pumpAndSettle();
      expect(
        find.text('Политика конфиденциальности MAXIM для iOS'),
        findsOneWidget,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      final support = find.text('Поддержка MAXIM');
      await t.ensureVisible(support);
      await t.pumpAndSettle();
      await t.tap(support);
      await t.pumpAndSettle();
      expect(find.text('support@darkmsg.ru'), findsOneWidget);
      expect(find.text('Написать письмо'), findsOneWidget);
      await t.tap(find.text('Закрыть'));
      await t.pumpAndSettle();
      expect(find.text('Настройки'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Settings show the other profile with an abbreviated number and no third slot',
    (tester) async {
      final storage = SecureStorage();
      await storage.saveAccount(
        id: 83,
        token: 'second',
        kind: 'web',
        name: 'Софья',
        phone: '•••• 1010',
      );
      await storage.saveAccount(id: 73, token: 'first', kind: 'ios');
      await mount(tester, _Client());
      expect(find.text('Софья'), findsOneWidget);
      expect(find.text('•••• 1010'), findsOneWidget);
      expect(find.text('Добавить профиль'), findsNothing);
      expect(find.text('Анна Петрова'), findsOneWidget);
      expect(find.textContaining('активного профиля'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('A hidden tab does not fetch a profile', (tester) async {
    final client = _Client();
    await mount(tester, client, active: false);
    expect(client.profileReads, 0);
  });

  testWidgets(
    'Profile has a single masked phone, live status and name editing',
    (tester) async {
      final client = _Client();
      await mount(tester, client);
      expect(find.text('Настройки'), findsOneWidget);
      expect(find.text('Анна Петрова'), findsOneWidget);
      expect(find.byType(MaxAvatar), findsOneWidget);
      expect(find.textContaining('•••• 4321'), findsOneWidget);
      expect(find.textContaining('7999000'), findsNothing);
      expect(find.text('На связи'), findsOneWidget);
      expect(find.textContaining('Сеть TLS'), findsNothing);
      expect(find.textContaining('Запросов входа — 2'), findsNothing);
      expect(find.text('Версия приложения'), findsNothing);
      expect(find.text('Избранное'), findsNothing);
      await tester.tap(find.byTooltip('Изменить имя'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '  Мария  ');
      await tester.pump();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(client.name, 'Мария');
      expect(find.text('Мария'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final policy = find.text('Политика конфиденциальности');
      await tester.ensureVisible(policy);
      await tester.pumpAndSettle();
      await tester.tap(policy);
      await tester.pumpAndSettle();
      expect(
        find.text('Политика конфиденциальности MAXIM для Android'),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('О приложении'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('О приложении'));
      await tester.pumpAndSettle();
      expect(find.text('Версия приложения'), findsOneWidget);
      expect(find.textContaining('Сеть TLS'), findsOneWidget);
      expect(find.textContaining('Запросов входа — 2'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Mismatched profile is ignored and theme selection works at narrow width',
    (tester) async {
      await mount(
        tester,
        _Client()
          ..returnedId = 91
          ..photo = 'https://i.oneme.ru/avatar',
      );
      expect(find.text('Анна Петрова'), findsNothing);
      expect(find.byType(MaxAvatar), findsNothing);
      for (final label in ['Тёмная', 'Светлая', 'Системная']) {
        await tester.ensureVisible(find.text('Оформление'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Оформление'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
        final theme = Theme.of(tester.element(find.byType(SettingsScreen)));
        if (label == 'Тёмная') expect(theme.brightness, Brightness.dark);
        if (label == 'Светлая') expect(theme.brightness, Brightness.light);
        expect(tester.takeException(), isNull);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Android opens chat-specific Dark Message settings',
    (tester) async {
      await mount(tester, _Client());
      expect(find.text('Госуслуги'), findsNothing);
      expect(find.text('Цифровой ID'), findsNothing);
      expect(find.text('Уведомления в фоне'), findsNothing);
      expect(find.byType(Switch), findsNothing);
      final notifications = tester.getCenter(find.text('Уведомления и звук'));
      final security = tester.getCenter(find.text('Безопасность'));
      final encryption = tester.getCenter(find.text('Dark Message'));
      final devices = tester.getCenter(find.text('Устройства'));
      final messages = tester.getCenter(find.text('Сообщения'));
      final contacts = tester.getCenter(find.text('Контакты'));
      expect(tester.getTopLeft(find.text('Устройства')).dx, 80);
      // The longer label can wrap on a compact screen.
      final labelHeight =
          tester.getSize(find.text('Уведомления и звук')).height;
      final rowHeight = (labelHeight + 20).clamp(56.0, double.infinity);
      expect(security.dy - notifications.dy, closeTo(rowHeight / 2 + 28.5, .1));
      expect(devices.dy - security.dy, closeTo(56.5, .1));
      expect(messages.dy - devices.dy, closeTo(56.5, .1));
      expect(contacts.dy - messages.dy, closeTo(56.5, .1));
      expect(encryption.dy - contacts.dy, closeTo(56.5, .1));
      await tester.ensureVisible(find.text('Dark Message'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark Message'));
      await tester.pumpAndSettle();
      // Аватар тоже показывает инициал «Я». Проверяем текст самой строки.
      final savedRow = find.byWidgetPredicate(
        (widget) =>
            widget is ListTile &&
            widget.title is Text &&
            (widget.title! as Text).data == 'Я',
      );
      expect(savedRow, findsOneWidget);
      expect(find.text('Скрытый'), findsNothing);
      expect(find.text('Из архива'), findsNothing);
      expect(find.byKey(const ValueKey('darkResumeSwitch')), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'избр');
      await tester.pumpAndSettle();
      expect(find.text('Я'), findsNothing);
      expect(find.text('Избранное'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '  СЕМЕН ');
      await tester.pumpAndSettle();
      expect(find.text('Семён'), findsOneWidget);
      expect(find.text('Избранное'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'An offline usage guide opens in settings on both platforms',
    (tester) async {
      await mount(tester, _Client());
      final guide = find.text('Как пользоваться MAXIM');
      await tester.ensureVisible(guide);
      await tester.pumpAndSettle();
      await tester.tap(guide);
      await tester.pumpAndSettle();
      expect(find.byType(UsageGuideScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Настройки'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'iOS retains the original profile and diagnostics',
    (tester) async {
      await mount(tester, _Client());
      expect(find.text('Безопасность'), findsOneWidget);
      expect(find.text('Изменить имя'), findsOneWidget);
      expect(find.textContaining('Сеть TLS'), findsOneWidget);
      expect(find.text('Версия приложения'), findsOneWidget);
      expect(find.text('Уведомления'), findsNothing);
      expect(find.text('Dark Message'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Both protection settings are reachable on mobile',
    (tester) async {
      await mount(tester, _Client());
      for (final page
          in {
            'Блокировка MAXIM': 'appLockSwitch',
            'Dark Message': 'darkResumeSwitch',
          }.entries) {
        final row = find.text(page.key);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        final toggle = find.byKey(ValueKey(page.value));
        expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
