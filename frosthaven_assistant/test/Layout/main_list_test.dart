import 'package:frosthaven_assistant/Resource/enums.dart';
import 'package:frosthaven_assistant/Resource/commands/add_standee_command.dart';
import 'package:frosthaven_assistant/Resource/commands/remove_character_command.dart';
import 'package:frosthaven_assistant/Layout/view_models/main_list_view_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/CharacterWidget/character_widget.dart';
import 'package:frosthaven_assistant/Layout/MainList/main_list.dart';
import 'package:frosthaven_assistant/Layout/MainList/main_list_item.dart';
import 'package:frosthaven_assistant/Layout/MonsterWidget/monster_widget.dart';
import 'package:frosthaven_assistant/Layout/background.dart';
import 'package:frosthaven_assistant/Resource/commands/add_character_command.dart';
import 'package:frosthaven_assistant/Resource/commands/add_monster_command.dart';
import 'package:frosthaven_assistant/Resource/commands/reorder_list_command.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  setUp(() {
    getIt<GameState>().clearList();
  });

  Future<void> pumpWidget(WidgetTester tester) async {
    final originalOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = originalOnError);
    FlutterError.onError = ignoreOverflowErrors;
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MainList())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    FlutterError.onError = originalOnError;
  }

  group('MainList', () {
    testWidgets('renders BackGround widget', (WidgetTester tester) async {
      await pumpWidget(tester);
      expect(find.byType(BackGround), findsOneWidget);
    });

    testWidgets('renders Scrollbar', (WidgetTester tester) async {
      await pumpWidget(tester);
      expect(find.byType(Scrollbar), findsOneWidget);
    });

    testWidgets('renders SingleChildScrollView', (WidgetTester tester) async {
      await pumpWidget(tester);
      expect(find.byType(SingleChildScrollView), findsAtLeast(1));
    });

    testWidgets('renders empty list without crashing when no items', (
      WidgetTester tester,
    ) async {
      await pumpWidget(tester);
      expect(find.byType(MainList), findsOneWidget);
      expect(find.byType(CharacterWidget), findsNothing);
      expect(find.byType(MonsterWidget), findsNothing);
    });

    testWidgets('renders CharacterWidget when a character is added', (
      WidgetTester tester,
    ) async {
      AddCharacterCommand('Blinkblade', 'Frosthaven', null, 1).execute();
      await pumpWidget(tester);
      expect(find.byType(CharacterWidget), findsOneWidget);
    });

    testWidgets('renders MonsterWidget when a monster is added', (
      WidgetTester tester,
    ) async {
      AddMonsterCommand(
        'Zealot',
        1,
        false,
        gameState: getIt<GameState>(),
      ).execute();
      await pumpWidget(tester);
      expect(find.byType(MonsterWidget), findsOneWidget);
    });

    testWidgets('renders both CharacterWidget and MonsterWidget together', (
      WidgetTester tester,
    ) async {
      AddCharacterCommand('Blinkblade', 'Frosthaven', null, 1).execute();
      AddMonsterCommand(
        'Zealot',
        1,
        false,
        gameState: getIt<GameState>(),
      ).execute();
      await pumpWidget(tester);
      expect(find.byType(CharacterWidget), findsOneWidget);
      expect(find.byType(MonsterWidget), findsOneWidget);
    });

    testWidgets('renders Item wrapper for each list element', (
      WidgetTester tester,
    ) async {
      AddCharacterCommand('Blinkblade', 'Frosthaven', null, 1).execute();
      await pumpWidget(tester);
      expect(find.byType(MainListItem), findsAtLeast(1));
    });

    testWidgets('scrollToTop does not crash when called with no clients', (
      WidgetTester tester,
    ) async {
      // Before any widget is pumped, scrollController has no clients
      MainList.scrollToTop();
      await pumpWidget(tester);
      MainList.scrollToTop(); // After pumping, has a client
      expect(find.byType(MainList), findsOneWidget);
    });
  });

  group('FLIP animation', () {
    testWidgets('translates items when list order changes', (
      WidgetTester tester,
    ) async {
      AddMonsterCommand(
        'Zealot',
        1,
        false,
        gameState: getIt<GameState>(),
      ).execute();
      AddMonsterCommand(
        'Vermling Raider',
        1,
        false,
        gameState: getIt<GameState>(),
      ).execute();

      final originalOnError = FlutterError.onError;
      addTearDown(() => FlutterError.onError = originalOnError);
      FlutterError.onError = ignoreOverflowErrors;

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: MainList())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Capture layout y-positions before the reorder.
      final monsterFinder = find.byType(MonsterWidget);
      final yBefore0 = tester.getTopLeft(monsterFinder.at(0)).dy;
      final yBefore1 = tester.getTopLeft(monsterFinder.at(1)).dy;
      expect(
        yBefore0,
        isNot(equals(yBefore1)),
        reason: 'Monsters must start at different y-positions for FLIP to work',
      );

      // Swap the two monsters.  ReorderListCommand calls updateList.notify()
      // internally, which fires _onUpdateList → _capturePositions + setState
      // + addPostFrameCallback.
      getIt<GameState>().action(
        ReorderListCommand(0, 1, gameState: getIt<GameState>()),
      );

      // One pump: rebuild + layout + post-frame callback (starts the
      // AnimationController via animateFrom).
      await tester.pump();

      // Advance the 500 ms animation to its midpoint.
      await tester.pump(const Duration(milliseconds: 250));

      // At the midpoint the FLIP offset should be ~half the item height.
      // We look for any Transform whose y-translation exceeds a small
      // threshold to avoid false positives from identity matrices.
      final transforms = tester
          .widgetList<Transform>(find.byType(Transform))
          .toList();
      // Matrix4 is column-major; y-translation is at storage index 13.
      final nonZeroYTranslations = transforms
          .map((t) => t.transform.storage[13].abs())
          .where((abs) => abs > 1.0)
          .toList();

      expect(
        nonZeroYTranslations,
        isNotEmpty,
        reason:
            'Expected at least one Transform with a non-zero '
            'y-translation at animation midpoint.\n'
            'All y-translations: ${transforms.map((t) => t.transform.storage[13]).toList()}',
      );
    });
  });

  group('Item widget', () {
    testWidgets('wraps CharacterWidget in AnimatedContainer', (
      WidgetTester tester,
    ) async {
      AddCharacterCommand('Blinkblade', 'Frosthaven', null, 1).execute();
      final character =
          getIt<GameState>().currentList.firstWhere((e) => e is Character)
              as Character;
      final originalOnError = FlutterError.onError;
      addTearDown(() => FlutterError.onError = originalOnError);
      FlutterError.onError = ignoreOverflowErrors;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MainListItem(data: character)),
        ),
      );
      await tester.pump();
      FlutterError.onError = originalOnError;
      expect(find.byType(AnimatedContainer), findsOneWidget);
      expect(find.byType(CharacterWidget), findsOneWidget);
    });

    testWidgets('wraps MonsterWidget in AnimatedContainer', (
      WidgetTester tester,
    ) async {
      AddMonsterCommand(
        'Zealot',
        1,
        false,
        gameState: getIt<GameState>(),
      ).execute();
      final monster =
          getIt<GameState>().currentList.firstWhere((e) => e is Monster)
              as Monster;
      final originalOnError = FlutterError.onError;
      addTearDown(() => FlutterError.onError = originalOnError);
      FlutterError.onError = ignoreOverflowErrors;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MainListItem(data: monster)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      FlutterError.onError = originalOnError;
      expect(find.byType(AnimatedContainer), findsOneWidget);
      expect(find.byType(MonsterWidget), findsOneWidget);
    });

    Future<void> dragFirstRowAndRemoveOne(
      WidgetTester tester, {
      required String remove,
    }) async {
      final gameState = getIt<GameState>();
      for (final name in ['Blinkblade', 'Banner Spear', 'Pain Conduit']) {
        AddCharacterCommand(
          name,
          'Frosthaven',
          null,
          1,
        ).execute();
      }
      await pumpWidget(tester);

      final originalOnError = FlutterError.onError;
      addTearDown(() => FlutterError.onError = originalOnError);
      FlutterError.onError = (details) {
        if (!details.exceptionAsString().contains('overflowed')) {
          originalOnError?.call(details);
        }
      };

      // Drag the last row to the top, removing a row on the way.
      final rows = find.byType(CharacterWidget);
      final target = tester.getCenter(rows.first);
      final gesture = await tester.startGesture(tester.getCenter(rows.last));
      await tester.pump(const Duration(seconds: 1));
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 500));

      gameState.action(
        RemoveCharacterCommand([
          gameState.currentList.firstWhere((e) => e.id == remove) as Character,
        ], gameState: gameState),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await gesture.moveTo(target);
      await tester.pump(const Duration(milliseconds: 500));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 1));
      FlutterError.onError = originalOnError;
    }

    testWidgets('a row removed during a drag does not break the reorder', (
      WidgetTester tester,
    ) async {
      await dragFirstRowAndRemoveOne(tester, remove: 'Blinkblade');

      expect(tester.takeException(), isNull);
      expect(getIt<GameState>().currentList.map((e) => e.id), [
        'Pain Conduit',
        'Banner Spear',
      ]);
    });

    testWidgets('removing the dragged row during a drag leaves the rest', (
      WidgetTester tester,
    ) async {
      await dragFirstRowAndRemoveOne(tester, remove: 'Pain Conduit');

      expect(tester.takeException(), isNull);
      expect(getIt<GameState>().currentList.map((e) => e.id), [
        'Blinkblade',
        'Banner Spear',
      ]);
    });

    testWidgets('does not crash when the screen has zero width', (
      WidgetTester tester,
    ) async {
      AddMonsterCommand(
        'Zealot',
        1,
        false,
        gameState: getIt<GameState>(),
      ).execute();
      // A standee, so that there is a row width to divide.
      AddStandeeCommand(
        1,
        null,
        'Zealot',
        MonsterType.normal,
        false,
        gameState: getIt<GameState>(),
      ).execute();
      late BuildContext context;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size.zero),
          child: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );

      expect(MainListViewModel().getItemHeights(context), [0.0]);
    });
  });
}
