import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/MonsterBox/monster_box.dart';
import 'package:frosthaven_assistant/Layout/MonsterWidget/monster_widget.dart';
import 'package:frosthaven_assistant/Resource/commands/add_monster_command.dart';
import 'package:frosthaven_assistant/Resource/commands/add_standee_command.dart';
import 'package:frosthaven_assistant/Resource/enums.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  testWidgets('a monster row built after the monster is gone draws no standees',
      (tester) async {
    final gameState = getIt<GameState>();
    gameState.clearList();
    AddMonsterCommand('Zealot', 1, false, gameState: gameState).execute();
    AddStandeeCommand(1, null, 'Zealot', MonsterType.normal, false,
            gameState: gameState)
        .execute();
    final monster = gameState.currentList.first as Monster;
    gameState.clearList();

    final originalOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = originalOnError);
    FlutterError.onError = ignoringOverflowErrors(originalOnError);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: MonsterWidget(data: monster)),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    FlutterError.onError = originalOnError;

    expect(tester.takeException(), isNull);
    expect(find.byType(MonsterBox), findsNothing);
  });
}
