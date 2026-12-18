// ignore_for_file: no-magic-number, avoid-late-keyword, avoid-top-level-members-in-tests, prefer-match-file-name, avoid-non-null-assertion

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/commands/set_level_command.dart';
import 'package:frosthaven_assistant/Resource/game_data.dart';
import 'package:frosthaven_assistant/Resource/game_event.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/connection.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/network/server.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ─── Wire-level client ────────────────────────────────────────────────────────

/// Minimal TCP client that parses S3nD:…[EOM] framed messages.
///
/// It does NOT use any app classes — it's a raw socket + framing helper used
/// to drive and observe the server protocol from the outside.
class WireClient {
  final Socket _socket;
  final _buffered = <String>[];
  final _pending = <Completer<String>>[];
  String _leftOver = '';

  WireClient._(this._socket) {
    _socket.cast<List<int>>().transform(utf8.decoder).listen(
      _onChunk,
      onDone: () {
        for (final c in _pending) {
          c.completeError(StateError('WireClient socket closed unexpectedly'));
        }
        _pending.clear();
      },
    );
  }

  static Future<WireClient> connect(String address, int port) async {
    final socket = await Socket.connect(address, port);
    socket.setOption(SocketOption.tcpNoDelay, true);
    socket.encoding = utf8;
    return WireClient._(socket);
  }

  void _onChunk(String chunk) {
    _leftOver += chunk;
    while (true) {
      const prefix = 'S3nD:';
      const suffix = '[EOM]';
      final start = _leftOver.indexOf(prefix);
      if (start == -1) break;
      final contentStart = start + prefix.length;
      final end = _leftOver.indexOf(suffix, contentStart);
      if (end == -1) break;
      final content = _leftOver.substring(contentStart, end);
      _leftOver = _leftOver.substring(end + suffix.length);
      _deliver(content);
    }
  }

  void _deliver(String content) {
    if (_pending.isNotEmpty) {
      _pending.removeAt(0).complete(content);
    } else {
      _buffered.add(content);
    }
  }

  /// Returns the raw content of the next framed message (S3nD:/[EOM] stripped).
  Future<String> receive({Duration timeout = const Duration(seconds: 5)}) {
    if (_buffered.isNotEmpty) return Future.value(_buffered.removeAt(0));
    final c = Completer<String>();
    _pending.add(c);
    return c.future.timeout(timeout, onTimeout: () {
      _pending.remove(c);
      throw TimeoutException('WireClient.receive timed out after $timeout');
    });
  }

  void send(String data) => _socket.write('S3nD:$data[EOM]');

  /// Sends the init handshake and returns the decoded init-response envelope.
  Future<StateEnvelope> doInit() async {
    send('init protocolVersion:1');
    final raw = await receive();
    final envelope = StateEnvelope.tryDecode(raw);
    assert(
        envelope != null, 'Init response was not a valid StateEnvelope: $raw');
    return envelope!;
  }

  Future<void> close() async {
    await _socket.close();
  }
}

// ─── Test globals ─────────────────────────────────────────────────────────────

late int _serverPort;
late GameState _serverGameState;
late Server _testServer;

Future<void> _setUpServer() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  final serverSettings = Settings();
  serverSettings.server.value = true;

  final serverConnection = Connection();
  final serverComm = Communication(connection: serverConnection);

  // Create GameState with injected Settings.
  // Network is resolved lazily via getIt<Network>() inside ActionHandler,
  // so we register it in GetIt after creating all objects (breaks the circular
  // GameState ↔ Network ↔ Server dependency).
  _serverGameState = GameState(
    communication: serverComm,
    settings: serverSettings,
  );

  _testServer = Server(
    gameState: _serverGameState,
    communication: serverComm,
    connection: serverConnection,
    settings: serverSettings,
  );

  // Register everything so internal getIt<T>() calls resolve correctly.
  // This test file runs in its own isolate so GetIt is always fresh here.
  getIt.registerSingleton<Settings>(serverSettings);
  getIt.registerSingleton<GameState>(_serverGameState);
  getIt.registerSingleton<Communication>(serverComm);
  getIt.registerSingleton<Connection>(serverConnection);
  getIt.registerSingleton<Network>(Network(server: _testServer));
  getIt.registerLazySingleton<GameData>(() => GameData());

  _serverGameState.init();
  await getIt<GameData>().loadData('assets/testData/');
  _serverGameState.load();

  // Start server on loopback, port 0 (OS assigns a free port).
  // startServerInternal loops forever — do NOT await it.
  // ignore: discarded_futures
  _testServer.startServerInternal('127.0.0.1', 0);

  for (var i = 0; i < 100; i++) {
    if (_testServer.serverSocket != null) break;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(_testServer.serverSocket, isNotNull,
      reason: 'Server failed to bind within 1 s');
  _serverPort = _testServer.serverSocket!.port;
}

// ─── Tests ────────────────────────────────────────────────────────────────────

void main() {
  setUpAll(_setUpServer);

  tearDownAll(() => _testServer.stopServer(null));

  // Reset the server's command history before each test so indices start at -1.
  setUp(() => _testServer.resetState());

  // ── Protocol basics ──────────────────────────────────────────────────────────

  group('init handshake', () {
    test('response is a valid JSON envelope with the current server index',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);

      final envelope = await client.doInit();

      expect(envelope.index, equals(_serverGameState.commandIndex.value));
      expect(envelope.state, isNotEmpty);
    });

    test('version mismatch returns Error response', () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);

      client.send('init protocolVersion:99'); // wrong protocol version
      final raw = await client.receive();

      expect(raw, startsWith('Error:'));
    });

    test('old client using legacy version: key returns user-friendly Error '
        'and has its connection closed', () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      // No addTearDown — server closes the connection; client.close() would
      // throw on an already-destroyed socket.

      client.send('init version:1302'); // pre-protocolVersion old format
      final raw = await client.receive();

      expect(raw, startsWith('Error:'),
          reason: 'Old clients must get a clear rejection');
      expect(raw.toLowerCase(), isNot(contains('malformed')),
          reason: '"malformed init message" is confusing to end-users; '
              'the message must tell them to update instead');

      // Server must close the connection after rejecting.
      // WireClient.onDone completes pending futures with StateError.
      await expectLater(
        client.receive(timeout: const Duration(milliseconds: 500)),
        throwsA(isA<StateError>()),
        reason: 'Server must close the socket after sending the rejection',
      );
    });
  });

  // ── State propagation ─────────────────────────────────────────────────────────

  group('state propagation', () {
    test('server-side action is pushed to connected clients', () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit(); // consume init response

      // Execute a command on the server while server-mode is active.
      _serverGameState.action(SetLevelCommand(3, null));

      // The server pushes the new state to all connected clients.
      final pushed = StateEnvelope.tryDecode(await client.receive());

      expect(pushed, isNotNull);
      expect(pushed!.index, equals(_serverGameState.commandIndex.value));
      expect(pushed.state, contains('"level":3'));
    });

    test('client action is forwarded to other connected clients', () async {
      final clientA = await WireClient.connect('127.0.0.1', _serverPort);
      final clientB = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(clientA.close);
      addTearDown(clientB.close);

      final initA = await clientA.doInit();
      await clientB.doInit(); // consume B's init

      // Client A submits an action at index 0 (first action).
      clientA.send(StateEnvelope(
        index: initA.index + 1,
        description: 'ActionFromA',
        eventJson: '{"type":"none"}',
        state: initA.state,
      ).encode());

      // Client B should receive the forwarded state.
      final forwarded = StateEnvelope.tryDecode(await clientB.receive());

      expect(forwarded, isNotNull);
      expect(forwarded!.index, equals(initA.index + 1));
    });

    test('sender does not receive its own action back', () async {
      final clientA = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(clientA.close);

      final initA = await clientA.doInit();

      clientA.send(StateEnvelope(
        index: initA.index + 1,
        description: 'ActionFromA',
        eventJson: '{"type":"none"}',
        state: initA.state,
      ).encode());

      // A should NOT receive its own action forwarded back.
      await expectLater(
        clientA.receive(timeout: const Duration(milliseconds: 300)),
        throwsA(isA<TimeoutException>()),
      );
    });
  });

  // ── Command-index sync (issue #10) ────────────────────────────────────────────

  group('command-index sync', () {
    test(
        'conflicting client action triggers Mismatch carrying the current index',
        () async {
      final clientA = await WireClient.connect('127.0.0.1', _serverPort);
      final clientB = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(clientA.close);
      addTearDown(clientB.close);

      final initA = await clientA.doInit();
      await clientB.doInit();

      final firstIndex = initA.index + 1;

      // Client A wins: its action is accepted at firstIndex.
      clientA.send(StateEnvelope(
        index: firstIndex,
        description: 'ActionA',
        eventJson: '{"type":"none"}',
        state: initA.state,
      ).encode());

      // Wait for B to receive the forwarded state from A's action so we know
      // the server has processed A before B sends its conflicting message.
      final forwarded = StateEnvelope.tryDecode(await clientB.receive());
      expect(forwarded?.index, equals(firstIndex));

      // Client B now sends an action at the *same* (already-consumed) index.
      clientB.send(StateEnvelope(
        index: firstIndex, // stale — conflict
        description: 'ActionB_conflict',
        eventJson: '{"type":"none"}',
        state: initA.state,
      ).encode());

      final rawMismatch = await clientB.receive();
      expect(rawMismatch, startsWith('Mismatch:'),
          reason: 'Server must reject the conflicting action');

      // The Mismatch payload must be a valid envelope carrying the current index
      // so the client can re-sync without manual intervention.
      final mismatch =
          StateEnvelope.tryDecode(rawMismatch.substring('Mismatch:'.length));
      expect(mismatch, isNotNull);
      expect(mismatch!.index, equals(firstIndex),
          reason: 'Mismatch must carry the server\'s current index');
      expect(mismatch.state, isNotEmpty,
          reason: 'Mismatch must carry current state for re-sync');
    });

    test('action with index lower than server index triggers Mismatch',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);

      final initEnvelope = await client.doInit();

      // Advance the server by two server-side actions.
      _serverGameState.action(SetLevelCommand(4, null));
      _serverGameState.action(SetLevelCommand(5, null));
      // Consume the two pushed updates.
      await client.receive();
      await client.receive();

      // Now send an action at an old index (below current server index).
      client.send(StateEnvelope(
        index: initEnvelope.index + 1, // server is at initEnvelope.index + 2
        description: 'OldAction',
        eventJson: '{"type":"none"}',
        state: initEnvelope.state,
      ).encode());

      final rawMismatch = await client.receive();
      expect(rawMismatch, startsWith('Mismatch:'));
      final mismatch =
          StateEnvelope.tryDecode(rawMismatch.substring('Mismatch:'.length));
      expect(mismatch?.index, equals(_serverGameState.commandIndex.value));
    });

    test('client can re-sync after Mismatch and retry at correct index',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      // Observer witnesses the retry being forwarded — more reliable than
      // polling commandIndex.value with a sleep.
      final observer = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      addTearDown(observer.close);

      await client.doInit();
      await observer.doInit();

      // Advance server index out of band so client's next action is stale.
      _serverGameState.action(SetLevelCommand(5, null));
      final serverIndex = _serverGameState.commandIndex.value;
      // Consume pushed updates.
      await client.receive();
      await observer.receive();

      // Client sends at a stale index (already consumed by the server action).
      client.send(StateEnvelope(
        index: serverIndex, // same as current → rejected
        description: 'StaleAction',
        eventJson: '{"type":"none"}',
        state: '{}',
      ).encode());

      final rawMismatch = await client.receive();
      expect(rawMismatch, startsWith('Mismatch:'));
      final mismatch =
          StateEnvelope.tryDecode(rawMismatch.substring('Mismatch:'.length))!;
      expect(mismatch.index, equals(serverIndex));

      // Re-sync: retry the action at mismatch.index + 1 using the mismatch state.
      client.send(StateEnvelope(
        index: mismatch.index + 1,
        description: 'RetriedAction',
        eventJson: '{"type":"none"}',
        state: mismatch.state,
      ).encode());

      // The observer must receive the forwarded update — confirms the server
      // accepted the retried action.
      final forwarded = StateEnvelope.tryDecode(await observer.receive());
      expect(forwarded, isNotNull);
      expect(forwarded!.index, equals(mismatch.index + 1),
          reason: 'Server should have accepted the retried action at the '
              'correct index');
    });
  });

  // ── Host returning from background (iOS) ─────────────────────────────────────

  group('reopenListener', () {
    test(
        'after iOS reclaims the listener, reopening lets clients in again '
        'without dropping anyone or losing history', () async {
      final existing = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(existing.close);
      await existing.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      await existing.receive(); // the pushed state
      final indexBefore = _serverGameState.commandIndex.value;

      // Simulate iOS reclaiming the suspended app's listening socket.
      await _testServer.serverSocket!.close();
      await expectLater(
        Socket.connect('127.0.0.1', _serverPort,
            timeout: const Duration(seconds: 1)),
        throwsA(isA<SocketException>()),
        reason: 'nobody can join while the listener is gone',
      );

      // The app comes back to the foreground.
      await _testServer.reopenListener();

      // New clients can join again, on the same port...
      final joining = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(joining.close);
      final init = await joining.doInit();

      // ...the game and its undo history are untouched...
      expect(_serverGameState.commandIndex.value, indexBefore);
      expect(init.index, indexBefore);
      expect(init.state, contains('"level":2'));

      // ...and the client that never left is still connected and in sync.
      _serverGameState.action(SetLevelCommand(4, null));
      final pushed = StateEnvelope.tryDecode(await existing.receive());
      expect(pushed!.state, contains('"level":4'));
    });

    test('reopening a healthy listener is harmless', () async {
      await _testServer.reopenListener();
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      final init = await client.doInit();
      expect(init.state, isNotEmpty);
    });
  });

  // ── Undo / redo sync ─────────────────────────────────────────────────────────

  group('undo and redo', () {
    test('after a host undo, clients are told the host\'s new position',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      await client.receive();
      _serverGameState.action(SetLevelCommand(3, null));
      await client.receive();

      _serverGameState.undo();
      final pushed = StateEnvelope.tryDecode(await client.receive())!;

      expect(pushed.state, contains('"level":2'));
      expect(pushed.index, _serverGameState.commandIndex.value,
          reason: 'the client sets its position from this index');
    });

    test('undo and redo are named, so clients can show what happened',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      final applied = StateEnvelope.tryDecode(await client.receive())!;

      _serverGameState.undo();
      final undone = StateEnvelope.tryDecode(await client.receive())!;
      _serverGameState.redo();
      final redone = StateEnvelope.tryDecode(await client.receive())!;

      final undoEvent = GameEvent.fromJsonString(undone.eventJson);
      final redoEvent = GameEvent.fromJsonString(redone.eventJson);
      expect(undoEvent, isA<UndoEvent>());
      expect((undoEvent as UndoEvent).description, applied.description);
      expect(redoEvent, isA<RedoEvent>());
      expect((redoEvent as RedoEvent).description, applied.description);
    });

    test('a joining client receives the host\'s full list of action names',
        () async {
      _serverGameState.action(SetLevelCommand(2, null));
      _serverGameState.action(SetLevelCommand(3, null));
      _serverGameState.undo(); // the second stays redoable

      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      final init = await client.doInit();

      expect(init.history, _serverGameState.commandDescriptions);
      expect(init.history, hasLength(2));
      expect(init.index, 0);
    });

    test('a client action after a host undo replaces the undone action',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      await client.receive();
      _serverGameState.action(SetLevelCommand(3, null));
      await client.receive();
      _serverGameState.undo(); // back to level 2, at position 0
      final afterUndo = StateEnvelope.tryDecode(await client.receive())!;
      expect(afterUndo.index, 0);

      // The client acts next, at position 1, from the level-2 state.
      client.send(StateEnvelope(
        index: afterUndo.index + 1,
        description: 'ClientAction',
        eventJson: '{"type":"none"}',
        state: afterUndo.state,
      ).encode());
      for (var i = 0;
          i < 100 && _serverGameState.commandIndex.value != 1;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(_serverGameState.commandIndex.value, 1);
      expect(_serverGameState.commandDescriptions, hasLength(2),
          reason: 'the undone action must be gone, not pushed after it');
      expect(_serverGameState.commandDescriptions[1], 'ClientAction');

      // Undoing the client's action on the host restores level 2.
      _serverGameState.undo();
      expect(_serverGameState.level.value, 2);
    });

    test('an undo asked before another player\'s action landed is refused, '
        'not applied to that action', () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      final seen = StateEnvelope.tryDecode(await client.receive())!;
      expect(seen.revision, isNotNull);

      // Another player's action lands; this player's undo was asked on the
      // game before it.
      _serverGameState.action(SetLevelCommand(3, null));
      await client.receive();
      final int before = _serverGameState.commandIndex.value;
      client.send('undo v:${seen.revision}');
      final reply = await client.receive();

      expect(reply, startsWith('Mismatch:'));
      expect(_serverGameState.commandIndex.value, before,
          reason: 'the other player\'s action must not be undone');
      expect(_serverGameState.level.value, 3);

      // Asked on the current game, it goes through.
      final current = StateEnvelope.tryDecode(reply.substring(9))!;
      client.send('undo v:${current.revision}');
      final undone = StateEnvelope.tryDecode(await client.receive())!;
      expect(undone.index, before - 1);
      expect(_serverGameState.level.value, 2);
    });

    test('a plain undo from an older client still works', () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(4, null));
      await client.receive();
      final int before = _serverGameState.commandIndex.value;
      client.send('undo');
      await client.receive();
      expect(_serverGameState.commandIndex.value, before - 1);
    });

    test('an action based on a position the host has since undone is '
        'refused, and the player resynced', () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      await client.receive();
      _serverGameState.action(SetLevelCommand(3, null));
      final atLevel3 = StateEnvelope.tryDecode(await client.receive())!;

      // Another player's undo reaches the host first...
      _serverGameState.undo();
      await client.receive();
      expect(_serverGameState.commandIndex.value, 0);

      // ...then this player's action, built on the pre-undo position.
      client.send(StateEnvelope(
        index: atLevel3.index + 1,
        description: 'StaleAction',
        eventJson: '{"type":"none"}',
        state: atLevel3.state,
      ).encode());
      final reply = await client.receive();

      expect(reply, startsWith('Mismatch:'),
          reason: 'the player gets the host\'s current game back');
      final resync = StateEnvelope.tryDecode(reply.substring(9))!;
      expect(resync.index, 0);
      expect(resync.history, _serverGameState.commandDescriptions);
      expect(_serverGameState.commandIndex.value, 0,
          reason: 'the undo must not be silently re-applied');
      expect(_serverGameState.level.value, 2);
      expect(_serverGameState.commandDescriptions,
          isNot(contains('StaleAction')));
    });

    test('after a host redo, clients are told the host\'s new position',
        () async {
      final client = await WireClient.connect('127.0.0.1', _serverPort);
      addTearDown(client.close);
      await client.doInit();
      _serverGameState.action(SetLevelCommand(2, null));
      await client.receive();
      _serverGameState.undo();
      await client.receive();

      _serverGameState.redo();
      final pushed = StateEnvelope.tryDecode(await client.receive())!;

      expect(pushed.state, contains('"level":2'));
      expect(pushed.index, _serverGameState.commandIndex.value);
    });
  });
}
