import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';
import 'package:mockito/mockito.dart';

import 'client_test.mocks.dart';

void main() {
  late MockConnection connection;
  late MockCommunication communication;
  late MockSettings settings;
  late Client client;
  late List<Completer<Socket>> pending;

  setUp(() {
    connection = MockConnection();
    communication = MockCommunication();
    final network = MockNetwork();
    settings = MockSettings();
    pending = [];
    final gs = GameState(communication: communication);
    if (!getIt.isRegistered<GameState>()) getIt.registerSingleton<GameState>(gs);
    when(settings.lastKnownPort).thenReturn('4567');
    when(settings.lastKnownConnection).thenReturn('127.0.0.1');
    final server = ValueNotifier<bool>(false);
    when(settings.server).thenReturn(server);
    when(settings.locale).thenReturn(ValueNotifier<String>('en'));
    final clientState = ValueNotifier<ClientState>(ClientState.disconnected);
    when(settings.client).thenReturn(clientState);
    when(settings.connectClientOnStartup).thenReturn(true);
    when(network.networkMessage).thenReturn(ValueNotifier<String>(''));
    when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    when(network.appInBackground).thenReturn(false);
    when(connection.established()).thenReturn(true);
    when(connection.connect(any, any)).thenAnswer((_) {
      final c = Completer<Socket>();
      pending.add(c);
      return c.future;
    });
    client = Client(gameState: gs, communication: communication,
        connection: connection, network: network, settings: settings);
  });

  MockSocket sock() {
    final s = MockSocket();
    when(s.remoteAddress).thenReturn(InternetAddress('127.0.0.1'));
    when(s.remotePort).thenReturn(4567);
    return s;
  }

  test('an attempt overtaken by a newer one is dropped, not left to kill '
      'the newer connection', () {
    fakeAsync((async) {
      client.reconnect('127.0.0.1'); // automatic retry A in flight
      async.flushMicrotasks();
      settings.client.value = ClientState.connecting; // the Retry button
      client.connect('127.0.0.1'); // manual attempt B in flight
      async.flushMicrotasks();
      expect(pending.length, 2);

      final a = sock();
      pending[0].complete(a); // A lands first
      async.flushMicrotasks();
      verify(a.destroy()).called(1);
      verifyNever(communication.listen(any, any, any));

      pending[1].complete(sock()); // B lands
      async.flushMicrotasks();
      expect(settings.client.value, ClientState.connected);
      verify(communication.listen(any, any, any)).called(1);
      verifyNever(connection.removeAll());
    });
  });

  test('an overtaken attempt failing does not flip the UI to disconnected',
      () {
    fakeAsync((async) {
      client.reconnect('127.0.0.1');
      async.flushMicrotasks();
      settings.client.value = ClientState.connecting;
      client.connect('127.0.0.1');
      async.flushMicrotasks();
      pending[0].completeError(const SocketException('refused'));
      async.flushMicrotasks();
      expect(settings.client.value, ClientState.connecting);
    });
  });

  test('cancel before the socket exists (address lookup) still cancels', () {
    fakeAsync((async) {
      client.connect('127.0.0.1');
      async.flushMicrotasks();
      client.cancelConnect(); // nothing to abort yet
      final s = sock();
      pending[0].complete(s);
      async.flushMicrotasks();
      expect(settings.client.value, ClientState.disconnected);
      verify(s.destroy()).called(1);
      verifyNever(connection.add(s));
      verifyNever(communication.listen(any, any, any));
    });
  });

  test('starting to host while an attempt is in flight drops that attempt',
      () {
    fakeAsync((async) {
      client.reconnect('127.0.0.1');
      async.flushMicrotasks();
      settings.server.value = true; // became a host meanwhile
      final s = sock();
      pending[0].complete(s);
      async.flushMicrotasks();
      expect(settings.client.value, ClientState.disconnected);
      expect(client.isReconnecting, isFalse);
      verify(s.destroy()).called(1);
      verifyNever(connection.add(s));
      verifyNever(communication.listen(any, any, any));
    });
  });
}
