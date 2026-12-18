import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant_server/game_server.dart';

import '../../Resource/action_handler.dart';
import '../../Resource/game_event.dart';
import '../../Resource/locale_utils.dart';
import '../../Resource/settings.dart';
import '../../Resource/state/game_state.dart';
import '../../l10n/app_localizations.dart';
import '../service_locator.dart';
import 'connection.dart';

class Client {
  String _leftOverMessage = "";
  bool _serverResponsive = true;

  // Consecutive ping windows the server has failed to answer. A single missed
  // pong is usually just a transient network hiccup, so tolerate a few before
  // treating the server as gone — dropping on the first miss disconnected
  // players too eagerly on flaky wifi.
  int _missedPongs = 0;
  static const int _maxMissedPongs = 2;

  bool _connectCancelled = false;

  // Set by any data from the server; cleared when a post-resume probe starts.
  bool _receivedSinceProbe = false;
  static const Duration _resumeProbeTimeout = Duration(seconds: 5);

  // Automatic reconnect after the connection drops on its own (host app
  // restarted, host Mac asleep, wifi blip). Attempts back off from
  // [_firstReconnectDelay] up to [_maxReconnectDelay] and stop once the delays
  // add up to [_reconnectWindow]. Any manual connect, a cancel, a manual
  // disconnect or starting a server stops it.
  static const Duration _firstReconnectDelay = Duration(seconds: 2);
  static const Duration _maxReconnectDelay = Duration(seconds: 15);
  static const Duration _reconnectWindow = Duration(minutes: 5);
  Timer? _reconnectTimer;
  // Runs for a while after an automatic reconnect; see _attemptReconnect.
  Timer? _stableTimer;
  static const Duration _stableAfter = Duration(seconds: 30);

  /// True while the client is trying to get back to its host on its own. The
  /// UI shows a banner for as long as this is set, with a button that calls
  /// [stopReconnecting].
  final ValueNotifier<bool> reconnecting = ValueNotifier<bool>(false);
  Duration _reconnectWaited = Duration.zero;
  Duration _nextReconnectDelay = _firstReconnectDelay;
  final GameState _gameState;
  final Communication _communication;
  final Connection _connection;
  final Network _network;
  final Settings _settings;

  AppLocalizations get _l10n {
    final code = _settings.locale.value;
    try {
      return lookupAppLocalizations(parseLocale(code));
    } catch (_) {
      return lookupAppLocalizations(const Locale('en'));
    }
  }

  Client({
    GameState? gameState,
    Communication? communication,
    Connection? connection,
    Network? network,
    Settings? settings,
  }) : _gameState = gameState ?? getIt<GameState>(),
       _communication = communication ?? getIt<Communication>(),
       _connection = connection ?? getIt<Connection>(),
       _network = network ?? getIt<Network>(),
       _settings = settings ?? getIt<Settings>();

  void _setNetworkMessage(String msg, {bool isError = false}) {
    _network.networkMessageIsError.value = isError;
    _network.networkMessage.value = msg;
  }

  /// Connects to [address] once, as asked for by the user. Stops any automatic
  /// reconnecting first, so this also serves to retry right away or to switch
  /// to a different host.
  Future<void> connect(String address) {
    _stopAutoReconnect();
    return _connect(address);
  }

  /// Connects to [address], and if that fails keeps retrying in the
  /// background with backoff. Used when the app itself decides to reconnect
  /// (on resume or startup), not for user-initiated connects.
  Future<void> reconnect(String address) async {
    // A device that has since become a host isn't looking for one. (Its
    // "reconnect on startup" setting can be left over from playing.)
    if (_settings.server.value) return;
    _stopAutoReconnect();
    reconnecting.value = true;
    return _attemptReconnect(address);
  }

  /// Whether a background reconnect is scheduled or in progress.
  bool get isReconnecting => reconnecting.value;

  /// The user gave up on the lost host (the banner's close button). Stops the
  /// retries, including an attempt that is in flight.
  void stopReconnecting() {
    if (!isReconnecting) return;
    final bool attemptInFlight =
        _settings.client.value == ClientState.connecting;
    _stopAutoReconnect();
    _settings.connectClientOnStartup = false;
    _settings.saveToDisk();
    if (attemptInFlight) {
      _connectCancelled = true;
      _connection.cancelConnect();
    }
  }

  Future<void> _attemptReconnect(String address) {
    _settings.client.value = ClientState.connecting;
    return _connect(address, retrying: true).whenComplete(() {
      if (_settings.client.value == ClientState.connected) {
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        reconnecting.value = false; // hides the banner
        // Keep the backoff and the give-up window until the connection has
        // held for a while: a host that accepts and drops straight away
        // would otherwise be retried every 2 seconds forever.
        _stableTimer?.cancel();
        _stableTimer = Timer(_stableAfter, () {
          _stableTimer = null;
          _reconnectWaited = Duration.zero;
          _nextReconnectDelay = _firstReconnectDelay;
        });
      }
    });
  }

  Future<void> _connect(String address, {bool retrying = false}) async {
    _serverResponsive = true;
    _missedPongs = 0;
    _connectCancelled = false;
    // This attempt's generation. Anything that starts another attempt or ends
    // the connection bumps it, so the attempt can tell it was overtaken.
    final int attempt = ++_pingGeneration;
    // Bumping the generation retires any chain from a previous connection, so
    // the old chain can no longer stand in for this one — clear the re-entrancy
    // guard too, or a reconnect that happens without an intervening _cleanup()
    // would end up with no ping chain at all.
    _pinging = false;
    try {
      int port = int.parse(_settings.lastKnownPort);
      debugPrint("port nr: ${port.toString()}");
      final socket = await _connection.connect(address, port);
      if (attempt != _pingGeneration) {
        // Overtaken (e.g. Retry pressed while an automatic retry was in
        // flight, or disconnected meanwhile). Letting this socket live would
        // tear down the newer connection when it closes.
        debugPrint("dropping superseded connection attempt");
        socket.destroy();
        return;
      }
      if (_settings.server.value) {
        // This device started hosting while the attempt was in flight.
        socket.destroy();
        _stopAutoReconnect();
        _settings.client.value = ClientState.disconnected;
        return;
      }
      if (_connectCancelled) {
        // Cancelled (or the banner's X) before the socket existed to abort,
        // e.g. during the address lookup.
        socket.destroy();
        throw const SocketException('connection cancelled');
      }
      _connection.add(socket);
      runZonedGuarded(
        () {
          _settings.client.value = ClientState.connected;
          String info = _l10n.clientConnectedTo(
              '${socket.remoteAddress.address}:${socket.remotePort}');
          debugPrint(info);
          _gameState.clearLocalCommands();
          _setNetworkMessage(info);
          if (Platform.isAndroid || Platform.isIOS) {
            _settings.connectClientOnStartup = true;
          }
          _settings.saveToDisk();
          _send("init protocolVersion:${GameServer.protocolVersion}");
          _sendPing();
          _listen();
        },
        (error, stack) {
          debugPrint('Client zone error: $error\n$stack');
          _setNetworkMessage(_l10n.clientError(error.toString()), isError: true);
        },
      );
    } catch (error) {
      if (attempt != _pingGeneration) {
        // A newer attempt (or a disconnect) owns the client state now.
        debugPrint("superseded connection attempt failed: $error");
        return;
      }
      if (retrying && !_connectCancelled) {
        // Stay quiet between attempts: the banner is already showing.
        debugPrint("reconnect attempt failed: $error");
        if (_settings.client.value == ClientState.connecting) {
          _settings.client.value = ClientState.disconnected;
        }
        // Only keep going if nothing (a manual connect, a stop) has taken
        // over while this attempt was in flight.
        if (reconnecting.value) {
          _scheduleReconnect(address);
        }
        return;
      }
      if (_connectCancelled) {
        debugPrint("client connect cancelled by user");
        _setNetworkMessage(_l10n.connectionCancelled);
      } else {
        debugPrint("client error: $error");
        _setNetworkMessage(_l10n.clientError(error.toString()), isError: true);
      }
      _settings.client.value = ClientState.disconnected;
      _settings.connectClientOnStartup = false;
      _settings.saveToDisk();
      _connectCancelled = false;
    }
  }

  /// Called when the app returns to the foreground.
  ///
  /// A brief trip away (e.g. pulling down Control Center on an iPad) leaves
  /// the socket perfectly healthy, so reconnecting unconditionally would tear
  /// down a working connection — and the replaced socket's onDone used to
  /// take the new one down with it. Instead, probe with a ping and reconnect
  /// only if the connection is gone or the server stays silent.
  void verifyConnectionAfterResume(String address) {
    if (_settings.server.value) return; // hosting, not looking for a host
    final ClientState state = _settings.client.value;
    if (state == ClientState.connecting) {
      return;
    }
    if (isReconnecting) {
      return; // already on it
    }
    if (state != ClientState.connected || !_connection.established()) {
      reconnect(address);
      return;
    }
    final int generation = _pingGeneration;
    // Only the latest probe judges: two resumes in quick succession (Control
    // Center twice) share the reply flag, so an earlier probe's timeout could
    // otherwise read the flag the later one just reset.
    final int probe = ++_probeCount;
    _receivedSinceProbe = false;
    _send("ping");
    Future.delayed(_resumeProbeTimeout, () {
      if (probe != _probeCount) return;
      if (!_settings.connectClientOnStartup) {
        return; // the user disconnected in the meantime
      }
      if (_network.appInBackground) {
        return; // gone again; the next resume checks afresh
      }
      final ClientState now = _settings.client.value;
      if (now == ClientState.connecting) {
        return;
      }
      if (now == ClientState.connected &&
          (generation != _pingGeneration || _receivedSinceProbe)) {
        return; // healthy, or already replaced by a newer connection
      }
      debugPrint("no reply from server after resume; reconnecting");
      _connection.removeAll();
      _cleanup();
      reconnect(address);
    });
  }

  /// Called when the connection drops without the user asking for it. Starts
  /// background reconnect attempts to the same host.
  int _probeCount = 0;

  void _onUnexpectedDrop() {
    final String address = _settings.lastKnownConnection;
    if (address.isEmpty || _settings.server.value) {
      _setNetworkMessage(_l10n.lostConnectionToServer, isError: true);
      return;
    }
    if (_stableTimer != null) {
      // Dropped again soon after reconnecting: carry on with the same
      // backoff and give-up window rather than starting afresh.
      _stableTimer?.cancel();
      _stableTimer = null;
      _reconnectTimer?.cancel();
    } else {
      _stopAutoReconnect();
    }
    reconnecting.value = true; // shows the banner
    _scheduleReconnect(address);
  }

  void _scheduleReconnect(String address) {
    if (_network.appInBackground) {
      // Pause rather than retry (or give up) out of sight: the return to
      // the foreground reconnects, starting a fresh round of retries.
      _stopAutoReconnect();
      _network.clientDisconnectedWhileInBackground = true;
      return;
    }
    final Duration delay = _nextReconnectDelay;
    if (_reconnectWaited + delay > _reconnectWindow) {
      _stopAutoReconnect();
      _settings.connectClientOnStartup = false;
      _settings.saveToDisk();
      // Sticky error toast; its Retry button calls connect().
      _setNetworkMessage(_l10n.reconnectFailed, isError: true);
      return;
    }
    _reconnectWaited += delay;
    final int nextMs = (delay.inMilliseconds * 3) ~/ 2;
    _nextReconnectDelay = Duration(
        milliseconds: nextMs < _maxReconnectDelay.inMilliseconds
            ? nextMs
            : _maxReconnectDelay.inMilliseconds);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      final ClientState state = _settings.client.value;
      if (_settings.server.value || state != ClientState.disconnected) {
        // Became a host, or something else already (re)connected.
        _stopAutoReconnect();
        return;
      }
      if (_network.appInBackground) {
        // Pause rather than retry (or give up) out of sight: the return to
        // the foreground reconnects, starting a fresh round of retries.
        _stopAutoReconnect();
        _network.clientDisconnectedWhileInBackground = true;
        return;
      }
      debugPrint("reconnect attempt to $address");
      _attemptReconnect(address);
    });
  }

  void _stopAutoReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stableTimer?.cancel();
    _stableTimer = null;
    _reconnectWaited = Duration.zero;
    _nextReconnectDelay = _firstReconnectDelay;
    reconnecting.value = false; // hides the banner
  }

  /// Aborts an in-progress connection attempt started via [connect]. The
  /// pending attempt then fails fast and is reported as cancelled rather than
  /// as an error.
  void cancelConnect() {
    _stopAutoReconnect();
    _connectCancelled = true;
    _connection.cancelConnect();
  }

  bool _pinging =
      false; //to not restart this ping sub process, if one is running

  /// Bumped whenever a connection starts or ends. A scheduled ping captures the
  /// value it was created under and drops out if it no longer matches, so a
  /// pending [Future.delayed] left over from a previous connection cannot
  /// attach itself to the next one.
  ///
  /// Without this, resuming from background produces two concurrent ping chains
  /// on one socket: the thawed chain from the old connection plus the one
  /// started by reconnect-on-resume. Beyond the doubled traffic, the two race
  /// on [_serverResponsive] — one clears it, the other's pong sets it — which
  /// makes the unresponsive-server watchdog unable to fire correctly at all.
  int _pingGeneration = 0;

  void _sendPing() {
    if (_connection.established() &&
        _settings.client.value == ClientState.connected &&
        !_pinging) {
      _pinging = true;
      final int generation = _pingGeneration;
      Future.delayed(const Duration(seconds: 12), () {
        if (generation != _pingGeneration) {
          return; //belongs to a connection that has since been replaced
        }
        _pinging = false;
        // Skip the ping while backgrounded: waking the radio every 12s is
        // disproportionately expensive on battery, and the watchdog below
        // would otherwise fire on a socket the OS has frozen and force a
        // spurious "server unresponsive" disconnect. Reschedule regardless so
        // the chain is still alive when the app comes back to the foreground.
        if (_network.appInBackground) {
          _serverResponsive = true;
          _sendPing();
          return;
        }
        if (_serverResponsive) {
          _missedPongs = 0;
        } else {
          _missedPongs++;
          if (_missedPongs >= _maxMissedPongs) {
            debugPrint(_l10n.serverUnresponsive);
            _connection.removeAll();
            _cleanup();
            _onUnexpectedDrop();
            return;
          }
        }
        _communication.sendToAll("ping");
        _serverResponsive = false; //set back to true when get response
        _sendPing();
      });
    }
  }

  void _listen() {
    // listen for responses from the server
    try {
      // Events from a socket that has since been replaced must not touch the
      // current connection: destroying the old socket fires its onDone, which
      // would otherwise run removeAll() and kill the new socket too.
      final int generation = _pingGeneration;
      bool isCurrent() => generation == _pingGeneration;
      _communication.listen(
        (Uint8List data) {
          if (isCurrent()) onListenData(data);
        },
        (Object error) {
          if (isCurrent()) onListenError(error);
        },
        () {
          if (isCurrent()) {
            onListenDone();
          } else {
            debugPrint('Ignoring close of a replaced connection.');
          }
        },
      );
    } catch (error) {
      debugPrint(error.toString());
      //_socket?.destroy();
      _setNetworkMessage(_l10n.clientListenError(error.toString()), isError: true);
      //_cleanup();
    }
  }

  void onListenDone() {
    debugPrint('Lost connection to server.');
    final bool inBackground = _network.appInBackground;
    if (inBackground && _serverResponsive) {
      _setNetworkMessage(
          '${_network.networkMessage.value} ${_l10n.lostConnectionToServer}',
          isError: true);
    }
    _connection.removeAll();
    _cleanup();
    // In the background, _cleanup() flags the drop and the resume handler
    // reconnects; retrying from the background would only wake the radio.
    if (!inBackground) {
      _onUnexpectedDrop();
    }
  }

  void onListenError(Object error) {
    debugPrint('Client error: ${error.toString()}');
    _setNetworkMessage(_l10n.clientError(error.toString()), isError: true);
  }

  void onListenData(Uint8List data) {
    _leftOverMessage += utf8.decode(data);

    // Use indexOf-based framing so that "S3nD:" inside a payload (e.g. in a
    // JSON game-state string) never creates false message boundaries.
    const String prefix = 'S3nD:';
    const String suffix = '[EOM]';
    while (true) {
      final int start = _leftOverMessage.indexOf(prefix);
      if (start == -1) break;
      final int contentStart = start + prefix.length;
      final int end = _leftOverMessage.indexOf(suffix, contentStart);
      if (end == -1) break;

      final String content = _leftOverMessage.substring(contentStart, end);
      _leftOverMessage = _leftOverMessage.substring(end + suffix.length);
      _serverResponsive = true;
      _receivedSinceProbe = true;
      _handleContent(content);
    }
  }

  void _handleContent(String message) {
    if (message.startsWith("Mismatch:")) {
      message = message.substring("Mismatch:".length);
      // Something this player did was refused: say so, even when the state
      // below is skipped.
      _setNetworkMessage(_l10n.stateMismatch);
      final int? answers = StateEnvelope.tryDecode(message)?.seq;
      if (answers != null && answers < _gameState.lastSentSeq) {
        // Answers an action this client has since followed with another,
        // made on a newer game; that one gets its own answer. Applying this
        // late resync would wipe the newer action from this screen.
        debugPrint('ignoring resync for overtaken action $answers');
        return;
      }
    }

    final StateEnvelope? envelope = StateEnvelope.tryDecode(message);
    if (envelope != null) {
      final GameEvent event = GameEvent.fromJsonString(envelope.eventJson);
      debugPrint(
        'Client Receive Data, index: ${envelope.index}, event:${event.runtimeType}',
      );
      // The revision first: anything reacting to the new state below acts
      // on this revision of the game.
      final int? revision = envelope.revision;
      if (revision != null) _gameState.hostRevision = revision;
      _gameState.loadFromData(envelope.state);
      // Keep the action names in step before commandIndex fires, so the
      // undo/redo labels and action log read the right entries.
      final List<String>? history = envelope.history;
      UndoNotice? notice;
      if (history != null) {
        _gameState.replaceHistory(history); // on connect or resync
      } else if (event is UndoEvent) {
        notice = UndoNotice(UndoNoticeKind.undo, event.description);
      } else if (event is RedoEvent) {
        _gameState.recordReceivedRedo(envelope.index, event.description);
        notice = UndoNotice(UndoNoticeKind.redo, event.description);
      } else if (envelope.description.isNotEmpty) {
        _gameState.recordReceivedAction(envelope.index, envelope.description);
      }
      // Set event before commandIndex fires so VLB callbacks see it. Undo and
      // redo replay no animations, same as on the host.
      _gameState.lastEvent.value =
          event is UndoEvent || event is RedoEvent ? const NoEvent() : event;
      _gameState.commandIndex.value = envelope.index;
      _gameState.updateAllUI();
      if (notice != null && notice.description.isNotEmpty) {
        _gameState.undoNotice.value = notice;
      }
      Future.delayed(
        const Duration(milliseconds: 100),
        () => _gameState.save(),
      );
    } else if (message.startsWith("Error")) {
      _setNetworkMessage(message, isError: true);
      disconnect(message);
    } else if (message.startsWith("ping")) {
      _send("pong");
    } else if (message.startsWith("pong")) {
      _serverResponsive = true;
      _missedPongs = 0;
    }
  }

  void _send(String data) {
    _communication.sendToAll(data);
  }

  void disconnect(String? message) {
    _stopAutoReconnect();
    message ??= _l10n.clientDisconnected;
    if (_connection.established()) {
      debugPrint(message);
      _setNetworkMessage(message, isError: true);
      _connection.removeAll();
      _settings.connectClientOnStartup = false;
      _settings.saveToDisk();
      _cleanup();
    }
  }

  void _cleanup() {
    _settings.client.value = ClientState.disconnected;
    _gameState.commandIndex.value = -1;
    _gameState.resetCommandHistory();
    _leftOverMessage = "";
    _pinging = false;
    _pingGeneration++;
    _missedPongs = 0;

    if (_network.appInBackground) {
      _network.clientDisconnectedWhileInBackground = true;
    }
    _serverResponsive = true;
  }
}
