// Over real sockets: a connect attempt overtaken by a newer one must not
// tear down the newer connection when it finishes after it. (With mocks the
// bug hid inside Connection.connect, which registered the socket, replacing
// the newer one to the same host, before the client could check.)
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/connection.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:mockito/mockito.dart';

import '../services/client_test.mocks.dart';

/// Holds the first attempt back until released, so it lands after the
/// newer one (as a slow lookup or connect on a busy network would).
class _SlowFirstConnection extends Connection {
  final release = Completer<void>();
  int _calls = 0;

  @override
  Future<Socket> connect(String address, int port) async {
    if (_calls++ == 0) await release.future;
    return super.connect(address, port);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an older attempt landing after the newer one leaves it connected',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = <Socket>[];
    server.listen((s) {
      accepted.add(s);
      s.listen((_) {}, onError: (_) {});
    });
    addTearDown(() async {
      for (final s in accepted) {
        s.destroy();
      }
      await server.close();
    });

    final settings = MockSettings();
    final state = ValueNotifier<ClientState>(ClientState.disconnected);
    final states = <ClientState>[];
    state.addListener(() => states.add(state.value));
    when(settings.client).thenReturn(state);
    when(settings.server).thenReturn(ValueNotifier<bool>(false));
    when(settings.locale).thenReturn(ValueNotifier<String>('en'));
    when(settings.lastKnownPort).thenReturn('${server.port}');
    when(settings.lastKnownConnection).thenReturn('127.0.0.1');
    when(settings.connectClientOnStartup).thenReturn(true);
    final network = MockNetwork();
    when(network.networkMessage).thenReturn(ValueNotifier<String>(''));
    when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    when(network.appInBackground).thenReturn(false);

    final connection = _SlowFirstConnection();
    final communication = Communication(connection: connection);
    final client = Client(
      gameState: GameState(communication: communication),
      communication: communication,
      connection: connection,
      network: network,
      settings: settings,
    );
    addTearDown(() => client.disconnect(null));

    final older = client.reconnect('127.0.0.1'); // automatic retry, held
    await Future<void>.delayed(const Duration(milliseconds: 200));
    state.value = ClientState.connecting; // what the Retry button does
    await client.connect('127.0.0.1'); // newer attempt lands first
    expect(state.value, ClientState.connected);

    connection.release.complete(); // the older one lands late
    await older;
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(state.value, ClientState.connected, reason: 'states: $states');
    expect(client.isReconnecting, isFalse);
    expect(connection.getAll(), hasLength(1));
  });
}
