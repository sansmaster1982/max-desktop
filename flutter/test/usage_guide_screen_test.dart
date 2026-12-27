import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/screens/usage_guide_screen.dart';

void main() {
  testWidgets('Guide opens a topic on demand and separates the two QR codes', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: UsageGuideScreen()));
    expect(find.text('Как пользоваться MAXIM'), findsOneWidget);
    expect(find.textContaining('У меня есть пароль'), findsNothing);
    expect(find.textContaining('Войти по QR-коду'), findsNothing);
    await tester.tap(find.text('Вход по QR-коду'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Войти по QR-коду'), findsOneWidget);
    expect(find.textContaining('Показать PIN'), findsNothing);
    final exchange = find.text('Обмен паролем чата по QR');
    await tester.ensureVisible(exchange);
    await tester.tap(exchange);
    await tester.pumpAndSettle();
    expect(find.textContaining('Показать PIN'), findsOneWidget);
    expect(find.textContaining('Открыть QR из галереи'), findsOneWidget);
  });

  testWidgets('Password help opens first and scrolls with large type', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: UsageGuideScreen(openPassword: true),
        ),
      ),
    );
    expect(find.text('Пароль для входа').hitTestable(), findsOneWidget);
    expect(find.textContaining('У меня есть пароль'), findsOneWidget);
    expect(find.textContaining('Изменить пароль'), findsOneWidget);
    expect(find.textContaining('спецсимвол'), findsOneWidget);
    expect(find.textContaining('разные аккаунты'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    final calls = find.text('Аудио- и видеозвонки');
    await tester.ensureVisible(calls);
    await tester.tap(calls);
    await tester.pumpAndSettle();
    expect(find.textContaining('без защиты Dark Message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('All help cards match the reader guide on a narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: UsageGuideScreen(),
        ),
      ),
    );
    final guide = File('GUIDE_RU.md').readAsStringSync().replaceAll('\r', '');
    // Only the help cards are rendered in the app. GitHub adds two appendices.
    final chapters = guide.split('\n## ').skip(1).toList();
    final sections = chapters.take(11).toList();
    expect(
      chapters.skip(11).map((chapter) => chapter.split('\n').first),
      orderedEquals(['Клавиатура Windows', 'Поддержать проект']),
    );
    expect(sections, hasLength(11));
    expect(find.byType(ExpansionTile), findsNWidgets(11));
    expect(
      guide,
      isNot(
        matches(RegExp(r'разные аккаунты|тем же номером|веб-сеанс|130\d\d')),
      ),
    );
    for (final section in sections) {
      final parts = section.trim().split('\n\n');
      final heading = find.text(parts.first);
      await tester.ensureVisible(heading);
      await tester.tap(heading);
      await tester.pumpAndSettle();
      final tile = find.ancestor(
        of: heading,
        matching: find.byType(ExpansionTile),
      );
      final texts = tester.widgetList<Text>(
        find.descendant(of: tile, matching: find.byType(Text)),
      );
      expect(texts.map((text) => text.data), orderedEquals(parts));
      final end = find.text(parts.last);
      await tester.ensureVisible(end);
      await tester.pumpAndSettle();
      expect(end.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
