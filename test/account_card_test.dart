import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/state/chats_controller.dart';
import 'package:maxim_messenger/state/connection_controller.dart';
import 'package:maxim_messenger/state/providers.dart';
import 'package:maxim_messenger/ui/screens/settings_screen.dart';
import 'package:maxim_messenger/ui/theme/app_theme.dart';
import 'package:maxim_messenger/ui/widgets/account_card.dart';

class _Client extends Fake implements MaxClient {
  _Client(this.myProfileId, this.maskedPhone);
  @override
  final int? myProfileId;
  @override
  final String? maskedPhone;
  @override
  String get transportName => 'WSS';
  @override
  int get reconnectCount => 0;
  @override
  int get loginCount => 1;
  @override
  String? get lastDisconnectReason => null;
}

class _Db extends Fake implements AppDatabase {
  int hidden = 2;

  @override
  Future<({int visible, int hidden})> chatCounts() async => (
    visible: 5,
    hidden: hidden,
  );
}

class _Chats extends ChatsListController {
  @override
  Future<List<MaxChat>> build() async => [];

  void changed() => state = const AsyncData([MaxChat(id: 72, title: 'Secret')]);
}

void main() {
  test(
    'Profile code is stable across platforms and requires a confirmed ID',
    () {
      expect(profileCheckCode(1122334455), '48C65E6388');
      for (final id in [null, 0, -1]) {
        expect(profileCheckCode(id), isNull);
      }
    },
  );

  testWidgets(
    'Settings show aggregate counts and a masked account offline',
    (tester) async {
      tester.view.physicalSize = const Size(330, 690);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = _Db();
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            maxClientProvider.overrideWithValue(
              _Client(1122334455, '•••• 1234'),
            ),
            chatsListProvider.overrideWith(_Chats.new),
            appDatabaseProvider.overrideWith((ref) async => db),
            connectionStateProvider.overrideWith(
              (ref) => Stream.value(MaxConnectionState.disconnected),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('•••• 1234'), findsOneWidget);
      expect(find.text('Нет связи'), findsOneWidget);
      expect(find.textContaining('Код сверки'), findsNothing);
      expect(find.textContaining('Загружено чатов'), findsNothing);
      await tester.ensureVisible(find.text('О приложении'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('О приложении'));
      await tester.pumpAndSettle();
      expect(find.textContaining('•••• 1234'), findsOneWidget);
      expect(find.textContaining('48C65E6388'), findsOneWidget);
      expect(find.textContaining('1122334455'), findsNothing);
      expect(find.text('Нет связи'), findsOneWidget);
      expect(find.textContaining('Мобильная бета 3'), findsOneWidget);
      expect(find.textContaining('Загружено чатов — 7'), findsOneWidget);
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(AccountCard)),
      );
      db.hidden = 3;
      (scope.read(chatsListProvider.notifier) as _Chats).changed();
      await tester.pumpAndSettle();
      expect(find.textContaining('скрыто сервером — 3'), findsOneWidget);
      expect(find.textContaining('Secret'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('No account details or chat query without a valid ID', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          maxClientProvider.overrideWithValue(_Client(null, '•••• 1234')),
          connectionStateProvider.overrideWith(
            (ref) => Stream.value(MaxConnectionState.connected),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('На связи'), findsOneWidget);
    expect(find.textContaining('1234'), findsNothing);
    expect(find.textContaining('Код сверки'), findsNothing);
    expect(find.text('Профиль не подтверждён'), findsOneWidget);
  });
}
