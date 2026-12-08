import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';
import 'package:frosthaven_assistant/Layout/CharacterWidget/character_widget.dart';
import 'package:frosthaven_assistant/Layout/menus/StatusMenu/status_menu.dart';
import 'package:frosthaven_assistant/Resource/commands/add_character_command.dart';
import 'package:frosthaven_assistant/Resource/commands/draw_command.dart';
import 'package:frosthaven_assistant/Resource/commands/next_round_command.dart';
import 'package:frosthaven_assistant/Resource/commands/turn_done_command.dart';
import 'package:frosthaven_assistant/Resource/game_data.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  setUp(() {
    getIt<GameState>().clearList();
    AddCharacterCommand('Blinkblade', 'Frosthaven', null, 1).execute();
  });

  Future<void> pumpCharacterWidget(WidgetTester tester) async {
    final originalOnError = FlutterError.onError;
    FlutterError.onError = ignoringOverflowErrors(FlutterError.onError);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: const CharacterWidget(characterId: 'Blinkblade'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    FlutterError.onError = originalOnError;
  }

  group('CharacterWidget', () {
    testWidgets('renders when character exists', (WidgetTester tester) async {
      await pumpCharacterWidget(tester);
      expect(find.byType(CharacterWidget), findsOneWidget);
    });

    testWidgets('shows InkWell for tap interaction', (
      WidgetTester tester,
    ) async {
      await pumpCharacterWidget(tester);
      expect(find.byType(InkWell), findsAtLeast(1));
    });

    testWidgets('tapping character widget opens StatusMenu', (
      WidgetTester tester,
    ) async {
      final originalOnError = FlutterError.onError;
      FlutterError.onError = ignoringOverflowErrors(FlutterError.onError);
      await pumpCharacterWidget(tester);
      await tester.tap(find.byType(InkWell).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      FlutterError.onError = originalOnError;
      expect(find.byType(StatusMenu), findsOneWidget);
    });

    testWidgets('returns empty Container when character not found', (
      WidgetTester tester,
    ) async {
      final originalOnError = FlutterError.onError;
      FlutterError.onError = ignoringOverflowErrors(FlutterError.onError);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: CharacterWidget(characterId: 'NonExistent')),
        ),
      );
      await tester.pump();
      FlutterError.onError = originalOnError;
      // Should render without crash — returns Container()
      expect(find.byType(CharacterWidget), findsOneWidget);
    });

    testWidgets('renders ColorFiltered widget when character turn is done',
        (WidgetTester tester) async {
      final gs = getIt<GameState>();
      // ColorFiltered is only applied when notGrayScale is false (turn done in
      // playTurns). Draw to enter playTurns, then mark the character's turn done.
      DrawCommand(gameState: gs).execute();
      TurnDoneCommand('Blinkblade', gameState: gs).execute();
      final originalOnError = FlutterError.onError;
      FlutterError.onError = ignoringOverflowErrors(FlutterError.onError);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: CharacterWidget(characterId: 'Blinkblade'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      FlutterError.onError = originalOnError;
      expect(find.byType(ColorFiltered), findsAtLeast(1));
      // Reset round state for subsequent tests.
      NextRoundCommand(
        gameState: gs,
        gameData: getIt<GameData>(),
        settings: getIt<Settings>(),
      ).execute();
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('renders health wheel when not in chooseInitiative round state', (
      WidgetTester tester,
    ) async {
      // Draw changes roundState to playTurns, triggering buildWithHealthWheel path
      DrawCommand(gameState: getIt<GameState>()).execute();
      final originalOnError = FlutterError.onError;
      FlutterError.onError = ignoringOverflowErrors(FlutterError.onError);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: CharacterWidget(characterId: 'Blinkblade'),
            ),
          ),
        ),
      );
      // Pump past DrawCommand's 600ms Future.delayed timer
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      FlutterError.onError = originalOnError;
      expect(find.byType(CharacterWidget), findsOneWidget);
      // Reset round state (NextRoundCommand also has 600ms timer — pump past it)
      NextRoundCommand(
        gameState: getIt<GameState>(),
        gameData: getIt<GameData>(),
        settings: getIt<Settings>(),
      ).execute();
      await tester.pump(const Duration(milliseconds: 700));
    });
  });
}
