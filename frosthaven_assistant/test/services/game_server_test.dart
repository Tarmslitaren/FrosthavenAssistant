// ignore_for_file: no-magic-number

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant_server/game_server.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';

import 'game_server_test.mocks.dart';

@GenerateNiceMocks([MockSpec<Socket>()])
void main() {
  group('GameServer.handleConnection', () {
    // Regression test for OSError errno=22 (EINVAL — "Invalid argument").
    // A client can disconnect between accept() and handleConnection, leaving
    // the socket fd already invalid. setOption() then throws SocketException.
    // Before the fix that exception was unhandled and propagated to Sentry.
    test('destroys socket and returns early when setOption throws EINVAL', () {
      final server = _StubGameServer();
      final socket = MockSocket();
      when(socket.setOption(SocketOption.tcpNoDelay, true)).thenThrow(
        const SocketException(
          'Invalid argument',
          osError: OSError('Invalid argument', 22),
        ),
      );

      expect(() => server.handleConnection(socket), returnsNormally);
      verify(socket.destroy());
    });

    test('decodes multi-byte UTF-8 split across TCP chunks', () async {
      final server = _StubGameServer();
      final socket = MockSocket();
      final controller = _stubSocketStream(socket);
      addTearDown(controller.close);

      server.handleConnection(socket);

      final envelope = GameServer.encodeStateEnvelope(
        index: 0,
        description: 'Björn',
        eventJson: '{}',
        state: '{}',
      );
      final bytes = Uint8List.fromList(utf8.encode('S3nD:$envelope[EOM]'));
      final splitIdx = _findBytePair(bytes, 0xC3, 0xB6);
      expect(splitIdx, greaterThan(0));

      // Send chunks split directly between the 2 bytes of 'ö' (0xC3, 0xB6).
      controller.add(Uint8List.sublistView(bytes, 0, splitIdx + 1));
      controller.add(Uint8List.sublistView(bytes, splitIdx + 1));
      await pumpEventQueue();

      expect(server.stateUpdates, hasLength(1));
      final update = server.stateUpdates.first;
      expect(update.client, same(socket));
      expect(update.message.index, equals(0));
      expect(update.message.description, equals('Björn'));
      expect(update.message.data, equals('{}'));
      expect(server.removedClients, isEmpty);
    });

    test('removes client connection on invalid UTF-8 bytes', () async {
      final server = _StubGameServer();
      final socket = MockSocket();
      final controller = _stubSocketStream(socket);
      addTearDown(controller.close);

      server.handleConnection(socket);

      controller.add(Uint8List.fromList([0xFF, 0xFE]));
      await pumpEventQueue();

      expect(server.removedClients, equals([socket]));
      expect(server.stateUpdates, isEmpty);
    });
  });
}

StreamController<Uint8List> _stubSocketStream(MockSocket socket) {
  final controller = StreamController<Uint8List>();
  when(
    socket.listen(
      any,
      onError: anyNamed('onError'),
      onDone: anyNamed('onDone'),
      cancelOnError: anyNamed('cancelOnError'),
    ),
  ).thenAnswer((invocation) {
    final onData =
        invocation.positionalArguments.first as void Function(Uint8List)?;
    final onError = invocation.namedArguments[#onError] as Function?;
    final onDone = invocation.namedArguments[#onDone] as void Function()?;
    final cancelOnError =
        invocation.namedArguments[#cancelOnError] as bool?;
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  });
  return controller;
}

int _findBytePair(List<int> bytes, int firstByte, int secondByte) {
  for (int i = 0; i < bytes.length - 1; i++) {
    if (bytes[i] == firstByte && bytes[i + 1] == secondByte) {
      return i;
    }
  }
  return -1;
}

// Minimal concrete GameServer for testing handleConnection in isolation.
class _StubGameServer extends GameServer {
  final List<({StateUpdateMessage message, Socket client})> stateUpdates = [];
  final List<Socket> removedClients = [];

  @override
  void resetState() {}
  @override
  void undoState() {}
  @override
  void redoState() {}
  @override
  void updateStateFromMessage(StateUpdateMessage message, Socket client) {
    stateUpdates.add((message: message, client: client));
  }
  @override
  void setNetworkMessage(String data) {}
  @override
  void send(String data) {}
  @override
  String currentStateMessage(String commandDescription) => '';
  @override
  Future<String> getConnectToIP() async => '';
  @override
  void sendPing() {}
  @override
  void addClientConnection(Socket client) {}
  @override
  void removeClientConnection(Socket client) {
    removedClients.add(client);
  }
  @override
  void removeAllClientConnections() {}
  @override
  void sendToOnly(String data, Socket client) {}
  @override
  void sendToOthers(String data, Socket client) {}
  @override
  void sendInitResponse(Socket client) {}
}
