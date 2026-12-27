import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/constants.dart';
import 'l10n/language.dart';
import 'state/appearance.dart';
import 'state/session_controller.dart';
import 'ui/screens/splash_screen.dart';
import 'ui/theme/app_theme.dart';
import 'ui/widgets/app_lock_gate.dart';

class MaximApp extends StatefulWidget {
  const MaximApp({super.key});

  @override
  State<MaximApp> createState() => _MaximAppState();
}

class _MaximAppState extends State<MaximApp> {
  Key _sessionKey = UniqueKey();
  SessionState? _signedOut;

  @override
  Widget build(BuildContext context) {
    final initial = _signedOut;
    // При выходе уничтожаем все маршруты, подписки и кэши провайдеров.
    // Повторное восстановление токена на этом же выходе недопустимо.
    return ProviderScope(
      key: _sessionKey,
      overrides: [
        if (initial != null)
          sessionProvider.overrideWith(
            () => SessionController(initial: initial),
          ),
      ],
      child: MaximView(
        protectSession: true,
        home: Consumer(
          builder: (context, ref, _) {
            ref.listen(sessionProvider, (prev, next) {
              final signedOut =
                  prev?.status == SessionStatus.signedIn &&
                  next.status == SessionStatus.signedOut;
              if (!signedOut && !next.restartScope) {
                return;
              }
              PaintingBinding.instance.imageCache
                ..clear()
                ..clearLiveImages();
              setState(() {
                _signedOut = next.restartScope ? null : next;
                _sessionKey = UniqueKey();
              });
            });
            return const SplashScreen();
          },
        ),
      ),
    );
  }
}

class MaximView extends ConsumerWidget {
  const MaximView({super.key, required this.home, this.protectSession = false});
  final Widget home;
  final bool protectSession;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    return ValueListenableBuilder<String?>(
      valueListenable: appLanguage,
      builder:
          (_, _, _) => MaterialApp(
            supportedLocales: appLocales,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            locale: appLanguage.selected,
            localeListResolutionCallback: appLanguage.resolve,
            builder: (context, navigator) {
              final child = appLanguage.buildLocalized(context, navigator);
              return protectSession ? AppLockGate(child: child) : child;
            },
            title: AppMeta.name,
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: themeMode,
            home: home,
          ),
    );
  }
}
