import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/own_stories.dart';
import 'package:maxim_messenger/l10n/language.dart';
import 'package:maxim_messenger/l10n/strings.dart';
import 'package:maxim_messenger/state/appearance.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/message_settings.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/state/session_controller.dart';
import 'package:maxim_messenger/state/windows_alerts.dart';
import 'package:maxim_messenger/ui/screens/settings_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';

class _Session extends SessionController {
  final choices = <int?>[];
  @override
  SessionState build() => const SessionState(status: SessionStatus.signedIn);
  @override
  Future<void> logout({int? keepDarkPasswordsFor}) async {
    choices.add(keepDarkPasswordsFor);
  }
}

class _Client extends Fake implements MaxClient {
  @override
  int get myProfileId => 25;
  @override
  String get maskedPhone => '•••• 4321';
  @override
  String get transportName => 'Test';
  @override
  int get reconnectCount => 0;
  @override
  int get loginCount => 1;
  @override
  String? get lastDisconnectReason => null;

  String first = 'Ирина';
  String last = 'Иванова';
  String bio = 'Обо мне';
  @override
  final Object callSession = Object();
  @override
  String? invitationText;
  @override
  Stream<void> get inviteChanges => const Stream.empty();
  final markers = <int>[];
  @override
  Future<OwnStoriesPage> ownStories({
    required int owner,
    required Object session,
    int marker = 0,
  }) async {
    expect(owner, myProfileId);
    expect(session, same(callSession));
    markers.add(marker);
    return (
      stories: [
        (id: 4, time: 1700000000000, video: false, views: 35, reactions: 5),
        if (marker != 0)
          (id: 3, time: 1690000000000, video: true, views: 19, reactions: 2),
      ],
      marker: marker == 0 ? 1700000000000 : null,
    );
  }

  final updates = <Map<String, String>>[];
  int returnedId = 25;
  int reads = 0;

  @override
  Future<Map<String, dynamic>> currentProfile() async {
    reads++;
    return {
      'contact': {
        'id': returnedId,
        'firstName': first,
        'lastName': last,
        'description': bio,
        'phone': 'full-number',
      },
    };
  }

  @override
  Future<Map<String, dynamic>> updateOwnProfile({
    required int owner,
    required Object session,
    String? firstName,
    String? lastName,
    String? description,
    String? photoToken,
  }) {
    expect(owner, myProfileId);
    expect(session, same(callSession));
    updates.add({
      if (firstName != null) 'firstName': firstName,
      if (lastName != null) 'lastName': lastName,
      if (description != null) 'description': description,
    });
    first = firstName ?? first;
    last = lastName ?? last;
    bio = description ?? bio;
    return currentProfile();
  }
}

class _Database extends Fake implements AppDatabase {
  @override
  Future<({int visible, int hidden})> chatCounts() async => (
    visible: 8,
    hidden: 1,
  );
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => const [
    MaxChat(id: 12, title: 'Команда'),
    MaxChat(id: 13, title: 'Скрытый', isHidden: true),
  ];

  @override
  Future<void> toggleMute(int chatId, bool muted) async {
    state = AsyncData([
      for (final chat in state.requireValue)
        if (chat.id == chatId) chat.copyWith(isMuted: muted) else chat,
    ]);
  }
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(() => appLanguage.value = null);

  Future<ProviderContainer> mount(
    WidgetTester tester,
    _Client client, {
    bool active = true,
    double width = 1000,
    _Session? session,
  }) async {
    tester.view.physicalSize = Size(width, 690);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(client),
          if (session != null) sessionProvider.overrideWith(() => session),
          appDatabaseProvider.overrideWith((_) async => _Database()),
          chatsListProvider.overrideWith(_Chats.new),
          connectionStateProvider.overrideWith(
            (_) => Stream.value(MaxConnectionState.connected),
          ),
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
    return ProviderScope.containerOf(
      tester.element(find.byType(SettingsScreen)),
    );
  }

  Future<void> open(WidgetTester tester, String key) async {
    final tile = find.byKey(ValueKey('settings-$key'));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Logout defaults to removal, cancel never persists the choice',
    (tester) async {
      final session = _Session();
      await mount(
        tester,
        _Client(),
        session: session,
        width: defaultTargetPlatform == TargetPlatform.windows ? 1000 : 360,
      );
      final tile = find.byKey(const ValueKey('keepDarkPasswordsOnLogout'));
      for (final result in <bool?>[null, false, true]) {
        final entry = find.text('Выйти из аккаунта');
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await tester.pumpAndSettle();
        expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
        expect(find.textContaining('будут удалены'), findsOneWidget);
        if (result != false) {
          await tester.tap(tile);
          await tester.pumpAndSettle();
          expect(tester.widget<CheckboxListTile>(tile).value, isTrue);
          expect(
            find.textContaining('После входа в этот же аккаунт'),
            findsOneWidget,
          );
        }
        await tester.tap(find.text(result == null ? 'Отмена' : 'Выйти'));
        await tester.pumpAndSettle();
        if (result == null) expect(session.choices, isEmpty);
      }
      expect(session.choices, [null, 25]);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets('Windows profile is verified and editable beside the menu', (
    tester,
  ) async {
    final client = _Client();
    await mount(tester, client);
    expect(client.reads, 1);
    expect(find.text('Ирина Иванова'), findsOneWidget);
    expect(find.text('•••• 4321'), findsOneWidget);
    expect(find.text('full-number'), findsNothing);
    expect(
      tester.getCenter(find.text('Настройки')).dx,
      lessThan(tester.getCenter(find.text('Редактировать профиль')).dx),
    );
    await tester.enterText(find.byType(TextFormField).at(1), ' Петрова ');
    await tester.pump();
    await tester.tap(find.text('Сохранить изменения'));
    await tester.pumpAndSettle();
    expect(client.first, 'Ирина');
    expect(client.last, 'Петрова');
    expect(find.text('Ирина Петрова'), findsOneWidget);
    await tester.ensureVisible(find.text('Выйти из аккаунта'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выйти из аккаунта'));
    await tester.pumpAndSettle();
    expect(find.text('Выйти из аккаунта?'), findsOneWidget);
    expect(find.textContaining('пароли чатов Dark Message'), findsOneWidget);
    expect(find.textContaining('QR-коду'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets(
    'Profiles offers logout below the picker and allows cancellation',
    (tester) async {
      await mount(tester, _Client());
      await open(tester, 'accounts');
      final logout = find.text('Выйти из аккаунта');
      expect(logout, findsOneWidget);
      expect(
        tester.getCenter(logout).dy,
        greaterThan(tester.getCenter(find.text('Добавить профиль')).dy),
      );
      await tester.tap(logout);
      await tester.pumpAndSettle();
      expect(find.text('Выйти из аккаунта?'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Добавить профиль'), findsOneWidget);
      expect(logout, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'Windows changes only the edited fields and preserves explicit clears',
    (tester) async {
      final client = _Client();
      await mount(tester, client);
      expect(find.text('Загрузить фото профиля'), findsOneWidget);
      expect(find.text('Обо мне'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).at(1), '');
      await tester.enterText(find.byType(TextFormField).last, 'Моя\nистория');
      await tester.pump();
      await tester.ensureVisible(find.text('Сохранить изменения'));
      await tester.tap(find.text('Сохранить изменения'));
      await tester.pumpAndSettle();
      expect(client.updates.single, {
        'lastName': '',
        'description': 'Моя\nистория',
      });
      await tester.enterText(find.byType(TextFormField).last, '');
      await tester.pump();
      await tester.ensureVisible(find.text('Сохранить изменения'));
      await tester.tap(find.text('Сохранить изменения'));
      await tester.pumpAndSettle();
      expect(client.updates.last, {'description': ''});
      expect(client.first, 'Ирина');
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'An invitation is displayed verbatim, only for manual selection',
    (tester) async {
      const invitation = 'Присоединяйтесь!\nhttps://max.ru/test';
      await mount(tester, _Client()..invitationText = invitation);
      await open(tester, 'invite');
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        invitation,
      );
      expect(find.textContaining('Ctrl+C'), findsOneWidget);
    },
    variant: windows,
  );

  testWidgets('The archive reads on demand and removes duplicate stories', (
    tester,
  ) async {
    final client = _Client();
    await mount(tester, client);
    expect(client.markers, isEmpty);
    await open(tester, 'stories');
    expect(find.textContaining('Просмотры — 35'), findsOneWidget);
    await tester.tap(find.text('Загрузить ещё'));
    await tester.pumpAndSettle();
    expect(client.markers, [0, 1700000000000]);
    expect(find.textContaining('Просмотры — 35'), findsOneWidget);
    expect(find.textContaining('Просмотры — 19'), findsOneWidget);
    expect(find.text('Загрузить ещё'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets('A hidden tab does not load the profile', (tester) async {
    final client = _Client();
    await mount(tester, client, active: false);
    expect(client.reads, 0);
  }, variant: windows);

  testWidgets('Storage offers the downloads folder and local chat count', (
    tester,
  ) async {
    await mount(tester, _Client(), width: 640);
    await open(tester, 'storage');
    final row = find.ancestor(
      of: find.text('Открыть папку загрузок'),
      matching: find.byType(ListTile),
    );
    expect(tester.widget<ListTile>(row).onTap, isNotNull);
    expect(find.textContaining('Загружено чатов — 9'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets('Menu remains visible when navigating between sections', (
    tester,
  ) async {
    await mount(tester, _Client(), width: 640);
    for (final key in [
      'accounts',
      'appLock',
      'dark',
      'messages',
      'help',
      'invite',
      'stories',
      'business',
    ]) {
      await open(tester, key);
      if (key == 'appLock' || key == 'dark') {
        expect(find.text('Windows Hello или PIN-код Windows'), findsOneWidget);
      }
      if (key == 'help') expect(find.text('help.max.ru'), findsOneWidget);
      expect(find.text('Настройки'), findsOneWidget);
      expect(find.text('Ирина Иванова'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  }, variant: windows);

  testWidgets('An unrelated contact cannot be edited', (tester) async {
    await mount(tester, _Client()..returnedId = 55);
    expect(find.text('Ирина Иванова'), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Повторить'), findsOneWidget);
  }, variant: windows);

  testWidgets(
    'Keyboard, appearance and language choices apply at minimum split width',
    (tester) async {
      final scope = await mount(tester, _Client(), width: 640);
      await open(tester, 'keyboard');
      expect(find.text('Ctrl+K'), findsOneWidget);
      expect(find.text('Ctrl+F'), findsOneWidget);
      expect(find.text('Ctrl+R'), findsOneWidget);
      await tester.tap(find.text('Нажав на Enter'));
      await tester.pumpAndSettle();
      expect(scope.read(sendOnEnterProvider), isTrue);
      await open(tester, 'appearance');
      await tester.tap(find.text('Тёмная'));
      await tester.pumpAndSettle();
      expect(scope.read(themeModeProvider), ThemeMode.dark);
      await open(tester, 'language');
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(appLanguage.value, 'en');
      await open(tester, 'about');
      expect(find.textContaining('• Windows'), findsOneWidget);
      expect(find.textContaining('Мобильная'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  for (final lang in languageNames.keys) {
    testWidgets(
      'Windows notification switches protect previews at split width ($lang)',
      (tester) async {
        setUiLanguage(lang);
        addTearDown(() => setUiLanguage('ru'));
        final client = _Client();
        final scope = await mount(tester, client, width: 640);
        final options = windowsNotificationsProvider(client.myProfileId);
        await open(tester, 'notifications');
        final banner = find.byKey(const ValueKey('windowsBanner'));
        final preview = find.byKey(const ValueKey('windowsPreview'));
        final sound = find.byKey(const ValueKey('windowsSound'));
        Future<void> toggle(Finder tile) async {
          await tester.ensureVisible(tile);
          await tester.pumpAndSettle();
          await tester.tap(tile);
          await tester.pumpAndSettle();
        }

        expect(tester.widget<SwitchListTile>(preview).onChanged, isNull);
        if (lang != 'ru') {
          expect(find.text('Показывать текст сообщений'), findsNothing);
          expect(find.text('Уведомления Windows'), findsNothing);
        }
        await toggle(banner);
        expect(scope.read(options).banner, isTrue);
        expect(scope.read(options).showText, isFalse);
        await toggle(preview);
        expect(scope.read(options).showText, isTrue);
        await toggle(sound);
        await toggle(banner);
        expect(scope.read(options).showText, isFalse);
        expect(scope.read(options).sound, isTrue);
        expect(tester.widget<SwitchListTile>(preview).onChanged, isNull);
        await toggle(banner);
        expect(scope.read(options).showText, isFalse);
        expect(tester.takeException(), isNull);
      },
      variant: windows,
    );
  }

  testWidgets('The chat flag is local and hidden chats are filtered out', (
    tester,
  ) async {
    final scope = await mount(tester, _Client());
    await open(tester, 'notifications');
    expect(find.text('Скрытый'), findsNothing);
    await tester.tap(find.text('Команда'));
    await tester.pumpAndSettle();
    expect(scope.read(chatsListProvider).requireValue.first.isMuted, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets('Narrow windows retain navigation and back', (tester) async {
    await mount(tester, _Client(), width: 390);
    expect(find.text('Редактировать профиль'), findsNothing);
    await open(tester, 'keyboard');
    expect(find.text('Ctrl+K'), findsOneWidget);
    expect(find.text('Ctrl+F'), findsOneWidget);
    expect(find.text('Ctrl+R'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: windows);
}
