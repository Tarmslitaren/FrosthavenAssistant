// ignore_for_file: no-magic-number, avoid-late-keyword, avoid-top-level-members-in-tests, prefer-match-file-name, avoid-non-null-assertion

// Real-time simulation of the situations players hit at the table: the host
// app quitting and coming back, the host Mac going to sleep, an iPad briefly
// leaving the app (Control Center), and switching to a different host while
// the client is still trying to reconnect.
//
// Uses the real Client, Connection and Communication classes over real TCP
// sockets on loopback, against a small stand-in host that speaks the same
// framing and answers pings. Nothing is faked in time, so the reconnect
// backoff and the unresponsive-server watchdog run at their real speeds —
// this file takes a couple of minutes. Run with:
//   flutter test test/integration/client_reconnect_simulation_test.dart
@Tags(['simulation'])
library;

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/connection.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:mockito/mockito.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/client_test.mocks.dart';

/// Stand-in for the host app: accepts connections and answers pings.
class FakeHost {
  final InternetAddress address;
  final int port;
  ServerSocket? _server;
  final _clients = <Socket>[];
  int connectionsAccepted = 0;
  bool _asleep = false;

  FakeHost(this.address, this.port);

  bool get isUp => _server != null;

  /// The host app starts (or restarts) its server.
  Future<void> start() async {
    _asleep = false;
    _server = await ServerSocket.bind(address, port,
        v6Only: address.type == InternetAddressType.IPv6);
    _server!.listen((client) {
      connectionsAccepted++;
      _clients.add(client);
      var leftOver = '';
      client.cast<List<int>>().transform(utf8.decoder).listen((chunk) {
        leftOver += chunk;
        while (true) {
          final start = leftOver.indexOf('S3nD:');
          if (start == -1) break;
          final end = leftOver.indexOf('[EOM]', start + 5);
          if (end == -1) break;
          final msg = leftOver.substring(start + 5, end);
          leftOver = leftOver.substring(end + 5);
          if (msg.startsWith('ping') && !_asleep) {
            client.write('S3nD:pong[EOM]');
          }
        }
      }, onError: (_) {}, onDone: () => _clients.remove(client));
    });
  }

  /// The host app quits: listening stops and every connection closes.
  Future<void> quit() async {
    await _server?.close();
    _server = null;
    for (final c in List.of(_clients)) {
      c.destroy();
    }
    _clients.clear();
  }

  /// The host Mac sleeps: nothing is accepted or answered, but the existing
  /// connections are not closed either — clients just hear silence.
  Future<void> sleep() async {
    _asleep = true;
    await _server?.close();
    _server = null;
  }
}

late Settings settings;
late MockNetwork network;
late Client client;
final messages = <String>[];
bool appInBackground = false;

ClientState get state => settings.client.value;

Future<void> waitFor(bool Function() condition, Duration timeout,
    {String what = 'condition'}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out after ${timeout.inSeconds}s waiting for $what. '
          'Client state: $state. Messages: $messages');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// A port that is free on both IPv4 and IPv6 loopback (the switch-host
/// scenario runs a second host on ::1 with the same port).
///
/// Picked below the range the OS hands out for port 0 and outgoing
/// connections (49152+ on macOS, 32768+ on Linux): these hosts go down and
/// come back on purpose, and while one is down an OS-assigned port could be
/// given to another test's server or socket, which the reconnecting client
/// would then reach instead.
final _random = Random();
Future<int> freePort() async {
  while (true) {
    final port = 20000 + _random.nextInt(12000);
    try {
      final v4 = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      try {
        final v6 = await ServerSocket.bind(InternetAddress.loopbackIPv6, port,
            v6Only: true);
        await v6.close();
        return port;
      } finally {
        await v4.close();
      }
    } on SocketException {
      // In use; try another.
    }
  }
}

void main() {
  // Plain test() bodies run on real timers, unlike testWidgets.
  TestWidgetsFlutterBinding.ensureInitialized();

  late int port;
  late FakeHost hostA;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    messages.clear();
    appInBackground = false;
    port = await freePort();

    settings = Settings();
    settings.lastKnownPort = '$port';
    settings.lastKnownConnection = '127.0.0.1';

    network = MockNetwork();
    final message = ValueNotifier<String>('');
    message.addListener(() {
      if (message.value.isNotEmpty) messages.add(message.value);
    });
    when(network.networkMessage).thenReturn(message);
    when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    when(network.appInBackground).thenAnswer((_) => appInBackground);

    final connection = Connection();
    final communication = Communication(connection: connection);
    client = Client(
      gameState: GameState(communication: communication, settings: settings),
      communication: communication,
      connection: connection,
      network: network,
      settings: settings,
    );

    hostA = FakeHost(InternetAddress.loopbackIPv4, port);
    await hostA.start();
  });

  tearDown(() async {
    // Hosts first, then let the client register the drop, then stop it: the
    // other way round, the drop would start fresh retries that outlive this
    // test and could connect to a later test's host.
    await hostA.quit();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    client.stopReconnecting();
    client.disconnect(null);
  });

  /// The client can see itself connected before the host's accept has run;
  /// quitting the host in between would close the connection uncounted.
  Future<void> accepted(FakeHost host, int count) => waitFor(
      () => host.connectionsAccepted >= count, const Duration(seconds: 5),
      what: 'host to accept connection $count');

  Future<void> connectToHost() async {
    final int before = hostA.connectionsAccepted;
    await client.connect('127.0.0.1');
    expect(state, ClientState.connected);
    await accepted(hostA, before + 1);
  }

  test('host app quits and restarts: client finds it again by itself',
      () async {
    await connectToHost();

    await hostA.quit();
    await waitFor(() => state != ClientState.connected,
        const Duration(seconds: 5),
        what: 'client to notice the host left');
    expect(client.reconnecting.value, isTrue, reason: 'banner should show');

    // Host is gone for 8 seconds, then the app is opened again.
    await Future<void>.delayed(const Duration(seconds: 8));
    expect(state, isNot(ClientState.connected));
    await hostA.start();

    await waitFor(() => state == ClientState.connected,
        const Duration(seconds: 20),
        what: 'automatic reconnect');
    expect(client.isReconnecting, isFalse);
    await accepted(hostA, 2);
    expect(hostA.connectionsAccepted, 2);
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('host Mac sleeps then wakes: client notices the silence and reconnects',
      () async {
    await connectToHost();

    await hostA.sleep();
    // Silent host: the watchdog needs two missed 12s pings (~24-36s).
    await waitFor(() => state != ClientState.connected,
        const Duration(seconds: 45),
        what: 'watchdog to detect the silent host');
    expect(client.isReconnecting, isTrue);

    await hostA.start(); // Mac wakes up
    await waitFor(() => state == ClientState.connected,
        const Duration(seconds: 20),
        what: 'reconnect after wake');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('iPad pulls down Control Center: connection is kept, no reconnect',
      () async {
    settings.connectClientOnStartup = true; // as on iOS after connecting
    await connectToHost();

    // inactive -> resumed, a second apart, like a Control Center swipe.
    appInBackground = true;
    await Future<void>.delayed(const Duration(seconds: 1));
    appInBackground = false;
    client.verifyConnectionAfterResume('127.0.0.1');

    // Past the 5s resume probe.
    await Future<void>.delayed(const Duration(seconds: 7));
    expect(state, ClientState.connected);
    expect(hostA.connectionsAccepted, 1,
        reason: 'a healthy connection must not be replaced');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('iPad comes back after the host restarted: reconnects on resume',
      () async {
    settings.connectClientOnStartup = true;
    await connectToHost();

    // iPad goes to the background; meanwhile the host restarts.
    appInBackground = true;
    await hostA.quit();
    await waitFor(() => state != ClientState.connected,
        const Duration(seconds: 5),
        what: 'drop while in background');
    expect(client.isReconnecting, isFalse,
        reason: 'no retrying from the background');
    await hostA.start();

    // Back to the app: same as the resumed handler for a background drop.
    appInBackground = false;
    await client.reconnect('127.0.0.1');
    await waitFor(() => state == ClientState.connected,
        const Duration(seconds: 5),
        what: 'reconnect on resume');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('switching to another host while retrying stops the retries',
      () async {
    final hostB = FakeHost(InternetAddress.loopbackIPv6, port);
    await hostB.start();
    try {
      await connectToHost();
      await hostA.quit();
      await waitFor(() => client.isReconnecting, const Duration(seconds: 5),
          what: 'retrying to start');

      // Player types the other host's address and presses Connect.
      settings.lastKnownConnection = '::1';
      await client.connect('::1');
      expect(state, ClientState.connected);
      expect(client.isReconnecting, isFalse);
      await accepted(hostB, 1);

      // Old host comes back: the client must stay with the new one.
      await hostA.start();
      await Future<void>.delayed(const Duration(seconds: 6));
      expect(state, ClientState.connected);
      expect(hostA.connectionsAccepted, 1);
      expect(hostB.connectionsAccepted, 1);
    } finally {
      await hostB.quit();
    }
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('pressing Connect while retrying reconnects right away', () async {
    await connectToHost();
    await hostA.quit();
    await waitFor(() => client.isReconnecting, const Duration(seconds: 5),
        what: 'retrying to start');
    await hostA.start();

    final stopwatch = Stopwatch()..start();
    await client.connect('127.0.0.1');
    expect(state, ClientState.connected);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(client.isReconnecting, isFalse);
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('player closes the banner with X: retries stop for good', () async {
    await connectToHost();
    await hostA.quit();
    await waitFor(() => client.isReconnecting, const Duration(seconds: 5),
        what: 'retrying to start');

    client.stopReconnecting(); // the banner's X
    expect(client.reconnecting.value, isFalse, reason: 'banner hides');

    await hostA.start();
    await Future<void>.delayed(const Duration(seconds: 8));
    expect(state, isNot(ClientState.connected));
    expect(hostA.connectionsAccepted, 1, reason: 'no more attempts');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('starting your own server stops the retries', () async {
    await connectToHost();
    await hostA.quit();
    await waitFor(() => client.isReconnecting, const Duration(seconds: 5),
        what: 'retrying to start');

    settings.server.value = true; // this device becomes the host
    await hostA.start();
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(state, isNot(ClientState.connected));
    expect(client.isReconnecting, isFalse);
    expect(hostA.connectionsAccepted, 1);
    settings.server.value = false;
  }, timeout: const Timeout(Duration(minutes: 1)));
}
