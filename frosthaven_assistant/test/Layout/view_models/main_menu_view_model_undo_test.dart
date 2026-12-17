// ignore_for_file: no-magic-number

import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/view_models/main_menu_view_model.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../../command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  late GameState gs;
  late Settings settings;
  late MainMenuViewModel vm;

  setUp(() {
    gs = getIt<GameState>();
    settings = getIt<Settings>();
    gs.resetCommandHistory();
    settings.client.value = ClientState.connected;
    vm = MainMenuViewModel(gameState: gs, settings: settings);
  });

  tearDown(() {
    settings.client.value = ClientState.disconnected;
    gs.resetCommandHistory();
    gs.commandIndex.value = -1;
  });

  group('client with the host\'s action names', () {
    setUp(() {
      // Three actions, the last one undone (redoable); at position 1.
      gs.replaceHistory(['Add Bandit', 'Draw card', 'Set Level']);
      gs.commandIndex.value = 1;
    });

    test('undo and redo are named', () {
      expect(vm.undoDescription, 'Draw card');
      expect(vm.redoDescription, 'Set Level');
    });

    test('undo and redo are enabled only when there is something to do', () {
      expect(vm.undoEnabled, isTrue);
      expect(vm.redoEnabled, isTrue);

      gs.commandIndex.value = 2; // nothing left to redo
      expect(vm.redoEnabled, isFalse);

      gs.commandIndex.value = -1; // nothing left to undo
      expect(vm.undoEnabled, isFalse);
    });

    test('an action from before joining has no name to show', () {
      gs.replaceHistory(['', 'Draw card']);
      gs.commandIndex.value = 0;
      expect(vm.undoDescription, isNull);
      expect(vm.redoDescription, 'Draw card');
    });
  });

  group('client of an older host that sends no names', () {
    test('keeps unnamed, always-enabled undo and redo', () {
      gs.recordReceivedAction(0, 'Draw card'); // seen, but not synced
      gs.commandIndex.value = 0;
      expect(gs.historySynced, isFalse);
      expect(vm.undoDescription, isNull);
      expect(vm.redoDescription, isNull);
      expect(vm.undoEnabled, isTrue);
      expect(vm.redoEnabled, isTrue);
    });
  });
}
