// ignore_for_file: no-magic-number

import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/action_handler.dart';
import 'package:frosthaven_assistant/Resource/commands/add_monster_command.dart';
import 'package:frosthaven_assistant/Resource/commands/imbue_element_command.dart';
import 'package:frosthaven_assistant/Resource/commands/set_level_command.dart';
import 'package:frosthaven_assistant/Resource/enums.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/connection.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import '../command/test_helpers.dart';

class _SentMessages extends Communication {
  _SentMessages() : super(connection: Connection());

  final messages = <String>[];

  @override
  void sendToAll(String data) => messages.add(data);
}

void main() {
  setUpAll(() async {
    await setUpGame();
  });

  setUp(() {
    getIt<GameState>().clearList();
  });

  group('ActionHandler', () {
    group('getCurrent', () {
      test('getCurrent returns the last executed command', () {
        final gs = getIt<GameState>();
        final cmd = SetLevelCommand(3, null);
        gs.action(cmd);
        expect(gs.getCurrent(), same(cmd));
        gs.undo();
      });
    });

    group('redo', () {
      test('redo restores state after undo', () {
        final gs = getIt<GameState>();
        // Two actions so gameSaveStates has enough entries for redo
        gs.action(SetLevelCommand(2, null));
        gs.action(SetLevelCommand(5, null));
        expect(gs.level.value, 5);
        gs.undo(); // back to level 2
        expect(gs.level.value, 2);
        gs.redo(); // forward to level 5
        expect(gs.level.value, 5);
        gs.undo();
        gs.undo();
      });

      test('redo is a no-op when there is nothing to redo', () {
        final gs = getIt<GameState>();
        gs.action(SetLevelCommand(4, null));
        // No undo performed, so redo should not crash and not change state
        final levelBefore = gs.level.value;
        gs.redo();
        expect(gs.level.value, levelBefore);
        gs.undo();
      });

      test('redo increments commandIndex', () {
        final gs = getIt<GameState>();
        gs.action(SetLevelCommand(2, null));
        gs.action(SetLevelCommand(3, null));
        final indexAfterActions = gs.commandIndex.value;
        gs.undo();
        expect(gs.commandIndex.value, indexAfterActions - 1);
        gs.redo();
        expect(gs.commandIndex.value, indexAfterActions);
        gs.undo();
        gs.undo();
      });
    });

    group('redo list cleanup', () {
      test('new action after undo clears the redo list', () {
        final gs = getIt<GameState>();
        gs.action(SetLevelCommand(3, null));
        gs.action(SetLevelCommand(4, null));
        //final indexBefore = gs.commandIndex.value;
        gs.undo(); // undo SetLevel(4), now commandIndex = indexBefore - 1
        // Do a new action — should clear SetLevel(4) from the redo list
        gs.action(SetLevelCommand(5, null));
        // commands length should equal commandIndex + 1 (no redo entries)
        expect(gs.commands.length - 1, gs.commandIndex.value);
        expect(gs.commandDescriptions.length - 1, gs.commandIndex.value);
        // Undo back to baseline
        gs.undo();
        gs.undo();
      });
    });

    group('maxUndo eviction', () {
      test('commands and gameSaveStates beyond maxUndo are nulled', () {
        final gs = getIt<GameState>();
        final maxUndo = gs.maxUndo;
        final startIndex = gs.commandIndex.value;

        // Execute maxUndo + 1 commands to trigger eviction
        for (int i = 0; i <= maxUndo; i++) {
          gs.action(SetLevelCommand((i % 7) + 1, null));
        }
        // After maxUndo+1 actions, the oldest command entry should be nulled
        expect(gs.commands[startIndex + 1], isNull);
        // gameSaveStates at oldest entry should also be nulled
        expect(gs.gameSaveStates[startIndex + 1], isNull);

        // Undo back to near the start (only valid undo states)
        for (int i = 0; i < maxUndo; i++) {
          gs.undo();
        }
      });
    });

    group('getCurrent edge cases', () {
      test('getCurrent throws when there is no valid command at current index',
          () {
        final gs = getIt<GameState>();
        // Reset so commandIndex is -1 (no commands executed yet).
        gs.commandIndex.value = -1;
        gs.resetCommandHistory();
        // getCurrent accesses _commands[commandIndex] — either a RangeError
        // (negative index) or TypeError (null-check on a null entry). Either
        // way it must throw an Error so callers know to guard the call site.
        expect(() => gs.getCurrent(), throwsA(isA<Error>()));
      });
    });

    group('redo after maxUndo eviction', () {
      test('redo from the oldest valid position does not crash', () {
        final gs = getIt<GameState>();
        final maxUndo = gs.maxUndo;

        // Execute maxUndo + 1 commands so the oldest save state is evicted.
        for (int i = 0; i <= maxUndo; i++) {
          gs.action(SetLevelCommand((i % 7) + 1, null));
        }

        // Undo all the way to the eviction boundary:
        // only the last maxUndo states are guaranteed non-null.
        for (int i = 0; i < maxUndo; i++) {
          gs.undo();
        }
        // commandIndex is now at the boundary; gameSaveStates[commandIndex + 1]
        // may be null (evicted). redo() must return early without crashing.
        expect(() => gs.redo(), returnsNormally);

        // Restore state for other tests.
        gs.undo();
      });
    });

    group('add monster then undo', () {
      test('undo after adding a monster removes it from the list', () {
        final gs = getIt<GameState>();
        gs.clearList();
        gs.action(AddMonsterCommand('Zealot', 1, false,
            gameState: getIt<GameState>()));
        expect(gs.currentList.any((e) => e.id == 'Zealot'), isTrue);
        gs.undo();
        expect(gs.currentList.any((e) => e.id == 'Zealot'), isFalse);
      });
    });

    group('undo with commandIndex beyond gameSaveStates (Sentry regression)', () {
      // Regression test for:
      // ArgumentError: RangeError (length): Invalid value: Not in inclusive range 0..1079: 1080
      // ActionHandler.undo — crash when commandIndex >= gameSaveStates.length.
      //
      // Cause: in the server multiplayer path, Server.updateStateFromMessage sets
      // commandIndex.value = message.index directly, then calls save().  After a
      // resetState() (history cleared) a client that was ahead can send a message
      // whose index ends up beyond the current gameSaveStates length after save().
      // A subsequent "undo" message from any client then crashes at
      // _gameSaveStates[commandIndex.value] with no upper-bound guard.
      test('does not crash when commandIndex >= gameSaveStates.length', () {
        final gs = getIt<GameState>();
        final settings = getIt<Settings>();

        // Build a small amount of history.
        gs.action(SetLevelCommand(3, null));
        gs.action(SetLevelCommand(4, null));

        // Advance commandIndex past the end of gameSaveStates, simulating the
        // server receiving a state message whose index was not matched by a save().
        gs.commandIndex.value = gs.gameSaveStates.length; // one beyond valid range

        // A client sends "undo" — the server calls undoState() → undo().
        // This must not throw a RangeError.
        settings.server.value = true;
        expect(() => gs.undo(), returnsNormally);
        settings.server.value = false;

        // Restore a clean state for subsequent tests.
        gs.commandIndex.value = -1;
        gs.resetCommandHistory();
      });
    });

    group('redo after connection reset in server mode', () {
      // Regression test for: ArgumentError: RangeError (length): Invalid value:
      // Valid value range is empty: -1 in ActionHandler.redo when a stale client
      // sends "redo" after the server resets its command history on reconnect.
      test('does not crash when commandIndex is -1 after connection reset', () {
        final gs = getIt<GameState>();
        final settings = getIt<Settings>();

        // Build some history so gameSaveStates has an entry to retain.
        gs.action(SetLevelCommand(3, null));

        // Simulate the server-side connection-reset sequence:
        // commandIndex → -1, command/description lists cleared, last save state kept.
        gs.commandIndex.value = -1;
        gs.resetCommandHistory();

        // Stale client sends "redo" before it has re-synced with the server.
        settings.server.value = true;
        expect(() => gs.redo(), returnsNormally);
        settings.server.value = false;
      });
    });
  });

  group('action names on clients', () {
    // A fresh handler per test; these methods only touch the name list.
    late GameState gs;
    setUp(() {
      gs = getIt<GameState>();
      gs.resetCommandHistory();
    });

    test('the host\'s list replaces whatever the client had', () {
      gs.recordReceivedAction(0, 'old');
      gs.replaceHistory(['a', 'b', 'c']);
      expect(gs.commandDescriptions, ['a', 'b', 'c']);
      expect(gs.historySynced, isTrue);
    });

    test('a new action is named at its position and ends any redo list', () {
      gs.replaceHistory(['a', 'b', 'c']); // b and c undone, redoable
      gs.recordReceivedAction(1, 'new');
      expect(gs.commandDescriptions, ['a', 'new']);
    });

    test('an action past the end appends, filling gaps from before joining',
        () {
      gs.recordReceivedAction(2, 'late');
      expect(gs.commandDescriptions, ['', '', 'late']);
      gs.recordReceivedAction(3, 'next');
      expect(gs.commandDescriptions, ['', '', 'late', 'next']);
    });

    test('a redo keeps later redoable actions', () {
      gs.replaceHistory(['a', 'b', 'c']);
      gs.recordReceivedRedo(1, 'b');
      expect(gs.commandDescriptions, ['a', 'b', 'c']);
    });

    test('resetting history forgets that it was synced', () {
      gs.replaceHistory(['a']);
      gs.resetCommandHistory();
      expect(gs.historySynced, isFalse);
      expect(gs.commandDescriptions, isEmpty);
    });
  });

  group('the revision a client sends', () {
    late _SentMessages sent;
    late GameState client;

    setUp(() {
      sent = _SentMessages();
      final settings = Settings();
      settings.client.value = ClientState.connected;
      client = GameState(communication: sent, settings: settings)..init();
      client.save();
    });

    /// Sends one of each and returns the revisions they went out with.
    List<int?> sendAll() {
      sent.messages.clear();
      client
        ..undo()
        ..redo()
        ..action(ImbueElementCommand(Elements.fire, false, gameState: client));
      final [undo, redo, action] = sent.messages;
      int? requested(String kind, String message) => int.tryParse(
          RegExp('^$kind v:(-?\\d+) ').firstMatch(message)?.group(1) ?? '');
      return [
        requested('undo', undo),
        requested('redo', redo),
        StateEnvelope.tryDecode(action)?.base,
      ];
    }

    test('is -1 until the host has sent one', () {
      expect(sendAll(), [-1, -1, -1]);
    });

    test('is the host\'s latest, which may be 0', () {
      client.hostRevision = 0;
      expect(sendAll(), [0, 0, 0]);
      client.hostRevision = 12;
      expect(sendAll(), [12, 12, 12]);
    });

    test('is -1 again after the connection is reset', () {
      // The host may have restarted and be counting from 0 again.
      client.hostRevision = 12;
      client.resetCommandHistory();
      expect(sendAll(), [-1, -1, -1]);
    });
  });

  group('undo notices', () {
    test('undo and redo announce the action by name', () {
      final gs = getIt<GameState>();
      final notices = <UndoNotice>[];
      void listener() => notices.add(gs.undoNotice.value!);
      gs.undoNotice.addListener(listener);
      addTearDown(() => gs.undoNotice.removeListener(listener));

      gs.action(SetLevelCommand(2, null));
      gs.action(SetLevelCommand(3, null));
      final name = gs.commandDescriptions[gs.commandIndex.value];
      gs.undo();
      gs.redo();

      expect(notices.map((n) => n.kind),
          [UndoNoticeKind.undo, UndoNoticeKind.redo]);
      expect(notices.map((n) => n.description), [name, name]);
      gs.undo();
      gs.undo();
    });

    test('nothing is announced when there is nothing to undo', () {
      final gs = getIt<GameState>();
      gs.resetCommandHistory();
      gs.commandIndex.value = -1;
      final before = gs.undoNotice.value;
      gs.undo();
      expect(gs.undoNotice.value, same(before));
    });
  });
}
