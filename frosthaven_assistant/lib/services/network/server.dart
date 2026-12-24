import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:frosthaven_assistant/Resource/game_event.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant_server/game_server.dart';

import '../../Resource/locale_utils.dart';
import '../../l10n/app_localizations.dart';
import '../service_locator.dart';
import 'communication.dart';
import 'connection.dart';
import 'network.dart';

class Server extends GameServer {
  final GameState _gameState;
  final Communication _communication;
  final Connection _connection;
  final Settings? _settingsOverride;

  Server(
      {GameState? gameState,
      Communication? communication,
      Connection? connection,
      Settings? settings})
      : _gameState = gameState ?? getIt<GameState>(),
        _communication = communication ?? getIt<Communication>(),
        _connection = connection ?? getIt<Connection>(),
        _settingsOverride = settings;

  Settings get _settings => _settingsOverride ?? getIt<Settings>();
  AppLocalizations get _l10n {
    final code = _settings.locale.value;
    try {
      return lookupAppLocalizations(parseLocale(code));
    } catch (_) {
      return lookupAppLocalizations(const Locale('en'));
    }
  }

  @override
  bool get serverEnabled {
    return _settings.server.value;
  }

  @override
  set serverEnabled(bool value) {
    _settings.server.value = value;
    super.serverEnabled = value;
  }

  @override
  Future<String> getConnectToIP() async {
    String connectTo = InternetAddress.anyIPv6.address; //"0.0.0.0";
    if (getIt<Network>().networkInfo.wifiIPv6.value.isNotEmpty &&
        !getIt<Network>().networkInfo.wifiIPv6.value.contains("Fail")) {
      connectTo = getIt<Network>().networkInfo.wifiIPv6.value;
    } else {
      getIt<Network>().networkInfo.wifiIPv6.value =
          connectTo; //if not on wifi show local ip
    }
    return connectTo;
  }

  @override
  void resetState() {
    _gameState.commandIndex.value = -1;
    _gameState.resetCommandHistory();
    _pinging = false;
    _chainAuthor = null;
    _chainBase = null;
    _chainRevision = -1;
    _chainHasUndoRedo = false;
  }

  @override
  void undoState() {
    _gameState.undo();
  }

  @override
  void redoState() {
    _gameState.redo();
  }

  static const String _noEventJson = '{"type":"none"}';

  // The host's live state, as every action broadcast sends. (This used to be
  // the newest snapshot, which after an undo still has the undone actions
  // applied: a player joining or resyncing then got the wrong board.)
  String _currentState() => _gameState.toString();

  // The player whose actions were the last changes to the game, and the
  // revision their first one was made on. Their client isn't sent its own
  // actions back, so quick follow-ups still carry that revision.
  Socket? _chainAuthor;
  int? _chainBase;
  int _chainRevision = -1;
  // Clients apply actions at once but wait for the host on undo/redo, so an
  // action sent before the undo/redo came back wasn't made on its result.
  bool _chainHasUndoRedo = false;

  /// Whether a message was made on the game as it is now. [carriesBoard] is
  /// true for an action, which brings the sender's whole board with it, and
  /// false for an undo/redo, which only asks the host to do it.
  bool _madeOnCurrentGame(int? base, Socket client,
      {required bool carriesBoard}) {
    if (base == null) return true; // older client: the index check only
    if (base == _gameState.revision) return true;
    if (carriesBoard && _chainHasUndoRedo) return false;
    return identical(client, _chainAuthor) &&
        base == _chainBase &&
        _chainRevision == _gameState.revision;
  }

  @override
  void updateStateFromMessage(StateUpdateMessage message, Socket client) {
    if (message.index > _gameState.commandDescriptions.length) {
      // client is too far in the future, force them back to the correct state
      // (only the sender is resynced, and told it was refused)
      _sendResync(client, seq: message.seq);
    } else if (message.index == _gameState.commandIndex.value + 1 &&
        _madeOnCurrentGame(message.base, client, carriesBoard: true)) {
      // Only the very next action, made on the game as it is now, is
      // accepted. Everything else triggers a Mismatch resync: it was made on
      // an outdated game and would overwrite the changes since.
      final int? base = message.base;
      if (base == null || base == _gameState.revision) {
        _chainAuthor = client;
        _chainBase = base;
        _chainHasUndoRedo = false;
      }
      _gameState.bumpRevision();
      _chainRevision = _gameState.revision;
      if (message.index >= 0) {
        _gameState.acceptClientAction(message.index, message.description);
      }
      _gameState.loadFromData(message.data);
      // Set event before commandIndex fires so VLB callbacks see it.
      _gameState.lastEvent.value = GameEvent.fromJsonString(message.eventJson);
      _gameState.commandIndex.value = message.index;
      _gameState.save();
      _gameState.updateAllUI();
      sendToOthers(
          StateEnvelope(
            index: _gameState.commandIndex.value,
            description: message.description,
            eventJson: message.eventJson,
            state: _currentState(),
            revision: _gameState.revision,
          ).encode(),
          client);
    } else {
      log('Got out-of-turn index, resyncing that client: received index: ${message.indexString} current index ${_gameState.commandIndex.value}');

      _sendResync(client, seq: message.seq);
    }
  }

  /// Overwrites [client]'s game with the host's, telling it its last
  /// request was refused. [seq] answers a numbered action (see
  /// [StateEnvelope.seq]).
  void _sendResync(Socket client, {int? seq}) {
    final idx = _gameState.commandIndex.value;
    final mismatchDesc =
        (idx >= 0 && idx < _gameState.commandDescriptions.length)
            ? _gameState.commandDescriptions[idx]
            : '';
    sendToOnly(
        "Mismatch:${StateEnvelope(
          index: idx,
          description: mismatchDesc,
          eventJson: _noEventJson,
          state: _currentState(),
          history: _gameState.commandDescriptions,
          revision: _gameState.revision,
          seq: seq,
        ).encode()}",
        client);
  }

  static final RegExp _requestRevision = RegExp(r' v:(-?\d+)');
  static final RegExp _requestSeq = RegExp(r' q:(\d+)');

  @override
  void processMessages(String message, Socket client) {
    if (message.startsWith('undo') || message.startsWith('redo')) {
      // Newer clients say which game their undo/redo was asked on. One asked
      // before another player's action landed would undo that action
      // instead of the one the player saw; refuse it and resync them.
      final String? rev = _requestRevision.firstMatch(message)?.group(1);
      final int? base = rev == null ? null : int.parse(rev);
      final String? seq = _requestSeq.firstMatch(message)?.group(1);
      if (!_madeOnCurrentGame(base, client, carriesBoard: false)) {
        log('Refusing out-of-date $message');
        // Echo the player's action number, so a later action of theirs that
        // the host accepted isn't wiped by this resync (see seq).
        _sendResync(client, seq: seq == null ? null : int.parse(seq));
        return;
      }
      final int before = _gameState.revision;
      final bool startsRun = base == null || base == before;
      super.processMessages(message, client);
      // Like an action, part of this player's run (undoing several steps
      // from the action log sends them all on the same game). Only if it
      // changed something: a redo with nothing to redo, say, mustn't take
      // the run from the player who is tapping.
      if (_gameState.revision != before) {
        if (startsRun) {
          _chainAuthor = client;
          _chainBase = base;
        }
        _chainRevision = _gameState.revision;
        _chainHasUndoRedo = true;
      }
      return;
    }
    super.processMessages(message, client);
  }

  @override
  void setNetworkMessage(String data) {
    // Translate known static messages; leave dynamic ones (IPs, errors) as-is.
    final bool isError = data.toLowerCase().contains('error') ||
        data.toLowerCase().contains('offline') ||
        data.toLowerCase().contains('mismatch') ||
        data.toLowerCase().contains('outdated');
    final String translated = switch (data) {
      'Server Offline' => _l10n.serverOffline,
      'Client left.' => _l10n.clientLeft,
      "Old client attempted to connect. Please update the app." =>
        _l10n.clientTooOld,
      _ => data,
    };
    getIt<Network>().networkMessageIsError.value = isError;
    getIt<Network>().networkMessage.value = translated;
  }

  @override
  String currentStateMessage(String commandDescription) {
    return StateEnvelope(
      index: _gameState.commandIndex.value,
      description: commandDescription,
      eventJson: _noEventJson,
      state: _currentState(),
      history: _gameState.commandDescriptions,
            revision: _gameState.revision,
    ).encode();
  }

  bool _pinging = false; //to not restart this ping sub process, if one is running
  @override
  void sendPing() {
    if (serverSocket != null &&
        _settings.server.value &&
        !_pinging) {
      _pinging = true;
      Future.delayed(const Duration(seconds: 20), () {
        _pinging = false;
        if (serverSocket == null || !_settings.server.value) {
          return;
        }
        // Skip the broadcast while backgrounded — the radio wakeup costs far
        // more battery than the keepalive is worth. Keep rescheduling so the
        // chain resumes on foreground. (Android hosting keeps its foreground
        // service, which is what actually holds the connection open there.)
        if (!getIt<Network>().appInBackground) {
          send("ping");
        }
        sendPing();
      });
    }
  }

  @override
  void addClientConnection(Socket client) {
    _connection.add(client);
  }

  @override
  void removeClientConnection(Socket client) {
    _connection.remove(client);
  }

  @override
  void removeAllClientConnections() {
    _connection.removeAll();
  }

  static const int _defaultPort = 4567;

  void startServer() {
    final int port =
        int.tryParse(_settings.lastKnownPort) ?? _defaultPort;
    startServerInternal(InternetAddress.anyIPv6.address, port);
  }

  @override
  void send(String data) {
    _communication.sendToAll(data);
  }

  @override
  void sendToOnly(String data, Socket client) {
    _communication.sendTo(client, data);
  }

  @override
  void sendToOthers(String data, Socket client) {
    _communication.sendToAllExcept(client, data);
  }

  @override
  void sendInitResponse(Socket client) {
    String commandDescription = "";
    if (_gameState.commandIndex.value > 0 &&
        _gameState.commandDescriptions.length > _gameState.commandIndex.value) {
      commandDescription =
          _gameState.commandDescriptions[_gameState.commandIndex.value];
    } else {
      //should not happen
      if (kDebugMode) {
        print("?");
      }
    }
    log('Server sends init response: "S3nD:Index:${_gameState.commandIndex.value}Description:$commandDescription');
    sendToOnly(
        StateEnvelope(
          index: _gameState.commandIndex.value,
          description: commandDescription,
          eventJson: _noEventJson,
          state: _currentState(),
          history: _gameState.commandDescriptions,
            revision: _gameState.revision,
        ).encode(),
        client);
  }
}
