import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/CharacterWidget/character_xp_widget.dart';
import 'package:frosthaven_assistant/Resource/commands/add_character_command.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  late Character character;
  var rowTaps = 0;

  setUp(() {
    getIt<GameState>().clearList();
    AddCharacterCommand('Blinkblade', 'Frosthaven', null, 1).execute();
    character = getIt<GameState>().currentList.first as Character;
    rowTaps = 0;
  });

  // Inside a tappable row, as in CharacterWidget.
  Future<void> pumpRow(WidgetTester tester, {bool show = true}) {
    return tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: show
              ? InkWell(
                  onTap: () => rowTaps++,
                  child: Center(
                    child: CharacterXPWidget(
                      character: character,
                      scale: 1,
                      shadow: const Shadow(),
                    ),
                  ),
                )
              : const SizedBox(),
        ),
      ),
    );
  }

  int xp() => character.characterState.xp.value;

  Future<void> tapXP(WidgetTester tester) async {
    // The number: the widget's own centre can be empty space.
    await tester.tap(find.descendant(
      of: find.byType(CharacterXPWidget),
      matching: find.byType(Text),
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  group('CharacterXPWidget', () {
    testWidgets('a single tap adds one XP', (tester) async {
      await pumpRow(tester);
      final before = xp();

      await tapXP(tester);
      await tester.pump(const Duration(milliseconds: 300));

      expect(xp(), before + 1);
      expect(rowTaps, 0);
    });

    testWidgets('a double tap removes one XP', (tester) async {
      await pumpRow(tester);
      await tapXP(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await tapXP(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final before = xp();

      await tapXP(tester);
      await tapXP(tester);
      await tester.pump(const Duration(milliseconds: 300));

      expect(xp(), before - 1);
      expect(rowTaps, 0);
    });

    testWidgets('removing the row just after a tap does nothing', (
      tester,
    ) async {
      await pumpRow(tester);
      final before = xp();

      await tapXP(tester);
      await pumpRow(tester, show: false);
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);
      expect(rowTaps, 0);
      expect(xp(), before);
    });
  });
}
