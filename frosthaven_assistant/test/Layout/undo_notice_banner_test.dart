// ignore_for_file: no-magic-number

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/undo_notice_banner.dart';
import 'package:frosthaven_assistant/Resource/action_handler.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  late GameState gs;

  Future<void> pump(WidgetTester tester) async {
    gs = getIt<GameState>();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: Stack(children: [UndoNoticeBanner(gameState: gs)]),
      ),
    ));
  }

  void notify(UndoNoticeKind kind, String description) =>
      gs.undoNotice.value = UndoNotice(kind, description);

  double opacity(WidgetTester tester) =>
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

  testWidgets('names what was undone, then fades away', (tester) async {
    await pump(tester);
    expect(opacity(tester), 0);

    notify(UndoNoticeKind.undo, 'Set Level');
    await tester.pump();
    expect(find.text('Undone: Set Level'), findsOneWidget);
    expect(opacity(tester), 1);

    await tester.pump(UndoNoticeBanner.visibleFor);
    expect(opacity(tester), 0);
  });

  testWidgets('quick successive undos merge into one count', (tester) async {
    await pump(tester);
    for (final name in ['C', 'B', 'A']) {
      notify(UndoNoticeKind.undo, name);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Undid 3 actions'), findsOneWidget);
    await tester.pump(UndoNoticeBanner.visibleFor);
  });

  testWidgets('a redo after undos starts a fresh banner', (tester) async {
    await pump(tester);
    notify(UndoNoticeKind.undo, 'A');
    await tester.pump(const Duration(milliseconds: 100));
    notify(UndoNoticeKind.redo, 'A');
    await tester.pump();
    expect(find.text('Redone: A'), findsOneWidget);
    await tester.pump(UndoNoticeBanner.visibleFor);
  });

  testWidgets('undos far apart are shown one at a time', (tester) async {
    await pump(tester);
    notify(UndoNoticeKind.undo, 'B');
    await tester.pump(const Duration(seconds: 2));
    notify(UndoNoticeKind.undo, 'A');
    await tester.pump();
    expect(find.text('Undone: A'), findsOneWidget);
    await tester.pump(UndoNoticeBanner.visibleFor);
  });

  testWidgets('never blocks taps on what is underneath', (tester) async {
    await pump(tester);
    notify(UndoNoticeKind.undo, 'A');
    await tester.pump();
    expect(
        find.ancestor(
            of: find.text('Undone: A'), matching: find.byType(IgnorePointer)),
        findsWidgets);
    await tester.pump(UndoNoticeBanner.visibleFor);
  });
}
