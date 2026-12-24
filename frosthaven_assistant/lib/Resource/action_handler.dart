import 'dart:developer';

import 'package:flutter/cupertino.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';

import '../services/network/communication.dart';
import '../services/network/network.dart';
import '../services/service_locator.dart';
import 'game_event.dart';
import 'state/game_state.dart';

/// A bare ChangeNotifier that exposes [notify] so callers outside this class
/// can fire listeners without needing a meaningful value.
class ListUpdateNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

enum UndoNoticeKind { undo, redo }

/// Something was undone or redone, for the banner that lets everyone at the
/// table follow along. A new instance per occurrence, so listeners fire even
/// when the same action is undone twice.
class UndoNotice {
  const UndoNotice(this.kind, this.description);

  final UndoNoticeKind kind;
  final String description;
}

class ActionHandler {
  final commandIndex = ValueNotifier<int>(-1);
  final List<Command?> _commands = [];
  final List<String> _commandDescriptions = []; //only used when connected
  final List<GameSaveState?> _gameSaveStates = [];

  List<Command?> get commands => List.unmodifiable(_commands);
  List<String> get commandDescriptions => List.unmodifiable(_commandDescriptions);
  List<GameSaveState?> get gameSaveStates => List.unmodifiable(_gameSaveStates);

  /// Resets all command/description/save-state history to a clean slate,
  /// keeping only the most recent save state as the baseline.
  void resetCommandHistory() {
    _commands.clear();
    _commandDescriptions.clear();
    _historySynced = false;
    hostRevision = null;
    if (_gameSaveStates.length > 1) {
      _gameSaveStates.removeRange(0, _gameSaveStates.length - 1);
    }
  }

  /// Clears only the local commands list (used when connecting to a server).
  void clearLocalCommands() {
    _commands.clear();
  }

  /// Fires on every undo and redo: locally, and on clients when the host
  /// reports one.
  final undoNotice = ValueNotifier<UndoNotice?>(null);

  bool _historySynced = false;

  /// Whether a client holds the host's full list of action names. False with
  /// a host too old to send it; the undo/redo UI then falls back to unnamed,
  /// always-enabled buttons.
  bool get historySynced => _historySynced;

  /// On a host: goes up on every change of the game (see
  /// [StateEnvelope.revision]).
  int _revision = 0;
  int get revision => _revision;
  void bumpRevision() => _revision++;

  /// On a client: the latest revision received from the host, sent back with
  /// this client's actions. Null until the host sends one (older hosts never
  /// do).
  int? hostRevision;

  /// On a client: the number of the latest action sent to the host (see
  /// [StateEnvelope.seq]).
  int lastSentSeq = 0;

  /// The revision to send with an action or request. The -1 default ensures
  /// clients don't masquerade as older (non-undo-capable) versions and
  /// prevents a race condition shortly after initial client connection.
  int get _baseRevision => hostRevision ?? -1;

  /// An undo/redo request to the host, saying which game it was based on, and
  /// this client's latest action number (echoed if refused, see
  /// [StateEnvelope.seq]). Older hosts match on the "undo"/"redo" prefix and
  /// ignore the rest.
  String _undoRedoRequest(String kind) =>
      '$kind v:$_baseRevision q:$lastSentSeq';

  /// Replaces the action names with the host's list (client, on connect or
  /// resync).
  void replaceHistory(List<String> descriptions) {
    _commandDescriptions
      ..clear()
      ..addAll(descriptions);
    _historySynced = true;
  }

  /// Records a new action at [index] (client): names it and, like any new
  /// action, drops whatever was redoable after it.
  void recordReceivedAction(int index, String description) {
    if (index < 0) return;
    while (_commandDescriptions.length < index) {
      _commandDescriptions.add(''); // gap from before we joined
    }
    if (_commandDescriptions.length == index) {
      _commandDescriptions.add(description);
    } else {
      _commandDescriptions[index] = description;
      _commandDescriptions.removeRange(index + 1, _commandDescriptions.length);
    }
  }

  /// Records that the action at [index] was redone (client). Unlike a new
  /// action, later redoable entries stay.
  void recordReceivedRedo(int index, String description) {
    if (index < 0) return;
    while (_commandDescriptions.length <= index) {
      _commandDescriptions.add('');
    }
    if (description.isNotEmpty) _commandDescriptions[index] = description;
  }

  /// Host side: a client's action is about to become action [index]. Treated
  /// like a local action: named at its position, with anything redoable after
  /// it dropped, names and snapshots alike. (Inserting instead left an undone
  /// action in the history as if still applied, and misaligned the snapshots
  /// a later undo restores.)
  void acceptClientAction(int index, String description) {
    recordReceivedAction(index, description);
    if (_gameSaveStates.length > index + 1) {
      _gameSaveStates.removeRange(index + 1, _gameSaveStates.length);
    }
  }

  String _descriptionAt(int index) =>
      index >= 0 && index < _commandDescriptions.length
          ? _commandDescriptions[index]
          : '';

  /// Appends a save-state snapshot. Called by [GameState.save] and [GameState.load].
  void addSaveState(GameSaveState state) {
    _gameSaveStates.add(state);
  }

  /// The event produced by the most recent state transition.
  ///
  /// Set before [commandIndex] fires so that [commandIndex] VLB callbacks
  /// can read the correct event during their rebuild.
  final lastEvent = ValueNotifier<GameEvent>(const NoEvent());

  final int maxUndo = 250;

  final updateList = ListUpdateNotifier();

  final GameState _gameState;
  final Communication _communication;
  final Settings? _settingsOverride;
  final Network? _networkOverride;

  ActionHandler({
    required GameState gameState,
    required Communication communication,
    Settings? settings,
    Network? network,
  })  : _gameState = gameState,
        _communication = communication,
        _settingsOverride = settings,
        _networkOverride = network;

  Settings get _settings => _settingsOverride ?? getIt<Settings>();
  Network get _network => _networkOverride ?? getIt<Network>();

  void updateAllUI() {
    updateList.notify();
    _gameState.notifyAllMonsterInstances();
  }

  Command getCurrent() {
    final cmd = _commands[commandIndex.value];
    if (cmd == null) throw StateError('No command at index ${commandIndex.value}');
    return cmd;
  }

  void undo() {
    bool isServer = _settings.server.value;
    bool isClient = _settings.client.value == ClientState.connected;
    if (!isClient) {
      if (commandIndex.value >= 0) {
        if (isServer) bumpRevision();
        // Guard against out-of-bounds access: in the server multiplayer path
        // updateStateFromMessage sets commandIndex directly then calls save()
        // once, which can leave commandIndex >= gameSaveStates.length.
        final saveState = commandIndex.value < _gameSaveStates.length
            ? _gameSaveStates[commandIndex.value]
            : null;
        if (saveState != null) {
          saveState.load(_gameState);
          saveState.saveToDisk(_gameState);
          if (!isServer && !isClient) {
            final cmd = commandIndex.value < _commands.length
                ? _commands[commandIndex.value]
                : null;
            cmd?.onUndo(); //undo only makes sure ui is updated
          } else {
            updateAllUI();
            //run generic update all function instead, as commands list is not retained

            //send last game state if connected
            if (isServer) {
              final idx = commandIndex.value;
              if (idx >= 0 && idx < _commandDescriptions.length) {
                log('server sends, undo index: $idx, description:${_commandDescriptions[idx]}');
                // The index is the position *after* the undo, which is what
                // clients adopt. (It used to be the position before, leaving
                // every client one step ahead of the host.)
                _network.server.send(StateEnvelope(
                  index: idx - 1,
                  description: _commandDescriptions[idx],
                  eventJson: UndoEvent(_commandDescriptions[idx]).toJsonString(),
                  state: saveState.getState(),
                  revision: _revision,
                ).encode());
              }
            }
          }
        }
        final String undone = _descriptionAt(commandIndex.value);
        lastEvent.value = const NoEvent();
        commandIndex.value--;
        if (saveState != null && undone.isNotEmpty) {
          undoNotice.value = UndoNotice(UndoNoticeKind.undo, undone);
        }
      }
    } else {
      // The host does the undo and reports it back, banner included.
      _communication.sendToAll(_undoRedoRequest("undo"));
    }
  }

  void redo() {
    bool isServer = _settings.server.value;
    bool isClient = _settings.client.value == ClientState.connected;
    if (!isClient) {
      bool redid = false;
      if (commandIndex.value < _commandDescriptions.length - 1) {
        lastEvent.value = const NoEvent();
        commandIndex.value++;
        if (isServer) bumpRevision();
        final nextIdx = commandIndex.value + 1;
        final nextState =
            (nextIdx < _gameSaveStates.length) ? _gameSaveStates[nextIdx] : null;
        if (nextState == null) return; // save state evicted by maxUndo
        nextState.load(_gameState);
        nextState.saveToDisk(_gameState);
        //also run generic update ui function
        updateAllUI();
        redid = true;
        final String redone = _descriptionAt(commandIndex.value);
        if (redone.isNotEmpty) {
          undoNotice.value = UndoNotice(UndoNoticeKind.redo, redone);
        }
      } else {
        //just send message to server
        _communication.sendToAll("redo");
      }

      // Send the new state if connected — only when something was redone:
      // a redo at the end of the history (two players pressing it at once,
      // or an older client whose redo is always enabled) must not broadcast
      // a redo that didn't happen.
      if (isServer && redid) {
        final idx = commandIndex.value;
        final nextIdx = idx + 1;
        final nextState =
            (nextIdx < _gameSaveStates.length) ? _gameSaveStates[nextIdx] : null;
        if (idx >= 0 && idx < _commandDescriptions.length && nextState != null) {
          log('server sends, redo index: $idx, description:${_commandDescriptions[idx]}');
          _network.server.send(StateEnvelope(
            index: idx,
            description: _commandDescriptions[idx],
            eventJson: RedoEvent(_commandDescriptions[idx]).toJsonString(),
            state: nextState.getState(),
            revision: _revision,
          ).encode());
        }
      }
    } else if (isClient) {
      _communication.sendToAll(_undoRedoRequest("redo"));
    }
  }

  void action(Command command) {
    bool isServer = _settings.server.value;
    bool isClient = _settings.client.value == ClientState.connected;

    command.execute();
    if (_commands.length > commandIndex.value) {
      _commands.insert(commandIndex.value + 1, command);
    } else {
      _commands.add(command);
    }
    // Names follow positions in the shared history, not this device's own
    // commands list: on a host or client that list only holds the actions
    // made here, so positioning by its length misplaced names (and kept
    // undone ones) whenever other devices had made the moves.
    recordReceivedAction(commandIndex.value + 1, command.describe());

    // Set event before commandIndex fires so VLB callbacks see the correct value.
    lastEvent.value = command.event;
    commandIndex.value++;

    //remove possible redo list
    if (_commands.length - 1 > commandIndex.value) {
      _commands.removeRange(commandIndex.value + 1, _commands.length);
    }
    if (_gameSaveStates.length > commandIndex.value + 1) {
      //remove future game states
      _gameSaveStates.removeRange(commandIndex.value + 1, _gameSaveStates.length);
    }

    _gameState.save(); //save after each action

    //send last game state if connected
    String description = command.describe();
    String eventJson = command.event.toJsonString();
    if (isServer) {
      log('server sends, index: ${commandIndex.value}, description:$description');
      bumpRevision();
      _network.server.send(StateEnvelope(
        index: commandIndex.value,
        description: description,
        eventJson: eventJson,
        state: _gameState.toString(),
        revision: _revision,
      ).encode());
    } else if (isClient) {
      log('client sends, index: ${commandIndex.value}, description:$description');
      _communication.sendToAll(StateEnvelope(
        index: commandIndex.value,
        description: description,
        eventJson: eventJson,
        state: _gameState.toString(),
        base: _baseRevision,
        seq: ++lastSentSeq,
      ).encode());
    }

    //TODO: this is breaking if command index is not in sync with commands. and in connected state.
    //really need to go over this again: do we really need to save commands at all, or are save states + descriptions enough also for offline?
    if (commandIndex.value >= maxUndo) {
      if (_commands.length > commandIndex.value) {
        _commands[commandIndex.value - maxUndo] = null;
      }
      if (_gameSaveStates.length > commandIndex.value - maxUndo) {
        _gameSaveStates[commandIndex.value - maxUndo] = null;
      }
    }
  }
}
