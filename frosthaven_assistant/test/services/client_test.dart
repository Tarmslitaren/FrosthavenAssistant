// ignore_for_file: missing-test-assertion

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:fluent_assertions/fluent_assertions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/communication.dart';
import 'package:frosthaven_assistant/services/network/connection.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:get_it/get_it.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';

import 'client_test.mocks.dart';

Client _sut = Client();
final _getIt = GetIt.instance;
const _address = '127.0.0.1';

@GenerateNiceMocks([
  MockSpec<Communication>(),
  MockSpec<Connection>(),
  MockSpec<Network>(),
  MockSpec<Settings>(),
  MockSpec<Socket>(),
  MockSpec<ValueNotifier<String>>(as: Symbol('MockValueNotifierString')),
  MockSpec<ValueNotifier<ClientState>>(
      as: Symbol('MockValueNotifierClientState'))
])
final _connection = MockConnection();
final _gameState = GameState(communication: _communication);
final _communication = MockCommunication();
final _network = MockNetwork();
final _settings = MockSettings();
final _valueNotifierString = MockValueNotifierString();
final _valueNotifierClientState = MockValueNotifierClientState();

List<String> _log = [];

void main() {
  setUpAll(() {
    when(_settings.lastKnownPort).thenReturn('0000');
    when(_settings.locale).thenReturn(ValueNotifier<String>('en'));
    when(_network.networkMessage).thenReturn(ValueNotifier<String>(''));
    when(_network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    _getIt.registerFactory<Connection>(() => _connection);
    _getIt.registerFactory<GameState>(() => _gameState);
    _getIt.registerFactory<Communication>(() => _communication);
    _getIt.registerFactory<Network>(() => _network);
    _getIt.registerFactory<Settings>(() => _settings);
  });

  test('connect creates client connection with server', _overridePrint(() {
    // arrange
    when(_network.networkMessage).thenReturn(_valueNotifierString);
    when(_settings.client).thenReturn(_valueNotifierClientState);

    // act
    _sut.connect(_address);

    // assert
    _log.any((element) => element.contains('port nr: 0')).shouldBeTrue();
  }));

  // Regression guard for a bug observed on device: after the app resumes from
  // background, the socket has been dropped and reconnect-on-resume opens a new
  // one — but the previous connection's pending ping `Future.delayed` thaws and
  // latches onto the replacement, so two chains ping the same socket forever.
  // Beyond the doubled traffic they race on the responsive flag, which breaks
  // the unresponsive-server watchdog.
  test('a ping scheduled by a replaced connection does not keep pinging', () {
    final connection = MockConnection();
    final communication = MockCommunication();
    final network = MockNetwork();
    final settings = MockSettings();
    final socket = MockSocket();

    when(settings.lastKnownPort).thenReturn('4567');
    when(settings.locale).thenReturn(ValueNotifier<String>('en'));
    when(settings.client)
        .thenReturn(ValueNotifier<ClientState>(ClientState.disconnected));
    // No saved host: a drop doesn't start automatic reconnecting, so only the
    // two explicit connects below run.
    when(settings.lastKnownConnection).thenReturn('');
    when(settings.server).thenReturn(ValueNotifier<bool>(false));
    when(network.networkMessage).thenReturn(ValueNotifier<String>(''));
    when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    when(network.appInBackground).thenReturn(false);
    when(socket.remoteAddress).thenReturn(InternetAddress('127.0.0.1'));
    when(socket.remotePort).thenReturn(4567);
    when(connection.connect(any, any)).thenAnswer((_) async => socket);
    when(connection.established()).thenReturn(true);

    final client = Client(
      gameState: _gameState,
      communication: communication,
      connection: connection,
      network: network,
      settings: settings,
    );

    fakeAsync((async) {
      client.connect(_address); // chain A, would ping at t=12s
      async.elapse(const Duration(seconds: 6));

      // The socket dies while the app is away; the resume path reconnects.
      final onDone = verify(communication.listen(any, any, captureAny))
          .captured
          .last as void Function()?;
      onDone?.call();
      client.connect(_address); // chain B, pings at t=18s
      async.elapse(const Duration(seconds: 14)); // to t=20s

      // Only chain B is alive, and it has pinged once, at t=18s.
      verify(communication.sendToAll('ping')).called(1);

      // Before the fix chain A also fired, at t=12s, and cleared the responsive
      // flag out from under chain B — so chain B read a pong it had no reason
      // to expect yet and force-disconnected a perfectly healthy connection.
      settings.client.value.shouldBe(ClientState.connected);
    });
  });

  group('resume and reconnect robustness', () {
    late MockConnection connection;
    late MockCommunication communication;
    late MockSettings settings;
    late Client client;
    late MockSocket socket;
    late ValueNotifier<String> message;
    late MockNetwork network;
    var inBackground = false;

    setUp(() {
      inBackground = false;
      connection = MockConnection();
      communication = MockCommunication();
      network = MockNetwork();
      settings = MockSettings();
      socket = MockSocket();
      message = ValueNotifier<String>('');

      when(settings.lastKnownPort).thenReturn('4567');
      when(settings.lastKnownConnection).thenReturn(_address);
      when(settings.server).thenReturn(ValueNotifier<bool>(false));
      when(settings.locale).thenReturn(ValueNotifier<String>('en'));
      when(settings.client)
          .thenReturn(ValueNotifier<ClientState>(ClientState.disconnected));
      when(settings.connectClientOnStartup).thenReturn(true);
      when(network.networkMessage).thenReturn(message);
      when(network.networkMessageIsError)
          .thenReturn(ValueNotifier<bool>(false));
      when(network.appInBackground).thenAnswer((_) => inBackground);
      when(socket.remoteAddress).thenReturn(InternetAddress('127.0.0.1'));
      when(socket.remotePort).thenReturn(4567);
      when(connection.connect(any, any)).thenAnswer((_) async => socket);
      when(connection.established()).thenReturn(true);

      client = Client(
        gameState: _gameState,
        communication: communication,
        connection: connection,
        network: network,
        settings: settings,
      );
    });

    // Regression: on reconnect, Connection.add destroys the old socket (same
    // server address and port), and destroying a socket fires its onDone.
    // That stale onDone ran removeAll() and took the new connection down —
    // seen on iPad when pulling down Control Center.
    test('closing a replaced socket does not drop the new connection', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        final oldOnDone = verify(communication.listen(any, any, captureAny))
            .captured
            .last as void Function()?;

        client.connect(_address);
        async.flushMicrotasks();
        oldOnDone?.call();

        settings.client.value.shouldBe(ClientState.connected);
        verifyNever(connection.removeAll());
      });
    });

    test('resume with a responsive server keeps the connection', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        final onData = verify(communication.listen(captureAny, any, any))
            .captured
            .last as void Function(Uint8List);

        client.verifyConnectionAfterResume(_address);
        onData(Uint8List.fromList(utf8.encode('S3nD:pong[EOM]')));
        async.elapse(const Duration(seconds: 6));

        verify(connection.connect(any, any)).called(1);
        settings.client.value.shouldBe(ClientState.connected);
      });
    });

    test('resume with a silent server reconnects', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();

        client.verifyConnectionAfterResume(_address);
        async.elapse(const Duration(seconds: 6));

        verify(connection.connect(any, any)).called(2);
      });
    });

    test('two resumes close together: an answered later probe keeps the '
        'connection', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        final onData = verify(communication.listen(captureAny, any, any))
            .captured
            .last as void Function(Uint8List);

        client.verifyConnectionAfterResume(_address); // Control Center...
        async.elapse(const Duration(seconds: 3));
        client.verifyConnectionAfterResume(_address); // ...and again
        // The first probe's time is up before the (slow) reply arrives.
        async.elapse(const Duration(milliseconds: 2500));
        onData(Uint8List.fromList(utf8.encode('S3nD:pong[EOM]')));
        async.elapse(const Duration(seconds: 6));

        verify(connection.connect(any, any)).called(1);
        verifyNever(connection.removeAll());
      });
    });

    void Function()? currentOnDone() =>
        verify(communication.listen(any, any, captureAny)).captured.last
            as void Function()?;

    void hostGoesAway() => when(connection.connect(any, any))
        .thenAnswer((_) async => throw const SocketException('refused'));

    void hostComesBack() =>
        when(connection.connect(any, any)).thenAnswer((_) async => socket);

    test('unexpected drop shows the banner and retries until the host is back',
        () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        hostGoesAway();
        currentOnDone()?.call();

        client.reconnecting.value.shouldBeTrue();
        async.elapse(const Duration(seconds: 20));
        settings.client.value.shouldBe(ClientState.disconnected);
        client.reconnecting.value.shouldBeTrue();

        hostComesBack();
        async.elapse(const Duration(seconds: 20));
        settings.client.value.shouldBe(ClientState.connected);
        client.reconnecting.value.shouldBeFalse();
      });
    });

    test('a host that accepts and drops straight away is retried with '
        'backoff, and given up on', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        // Every connection the host accepts closes again at once.
        var accepted = 0;
        when(connection.connect(any, any)).thenAnswer((_) async {
          accepted++;
          Timer(const Duration(milliseconds: 10),
              () => currentOnDone()?.call());
          return socket;
        });
        currentOnDone()?.call();

        async.elapse(const Duration(seconds: 30));
        // Without backoff this was one attempt every 2 s (15 here).
        expect(accepted, lessThanOrEqualTo(6));

        async.elapse(const Duration(minutes: 10));
        client.reconnecting.value.shouldBeFalse();
        message.value.shouldBe('Could not reconnect to server.');
      });
    });

    test('retries pause while the app is in the background, and the return '
        'to the foreground reconnects', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        hostGoesAway();
        currentOnDone()?.call();
        async.elapse(const Duration(seconds: 5)); // a few attempts
        clearInteractions(connection);

        inBackground = true; // e.g. Android, where timers keep running
        async.elapse(const Duration(minutes: 10));

        verifyNever(connection.connect(any, any));
        client.reconnecting.value.shouldBeFalse();
        verify(network.clientDisconnectedWhileInBackground = true);
        message.value.shouldNotBe('Could not reconnect to server.');
      });
    });

    test('going to the background during the last attempt pauses rather '
        'than giving up', () {
      fakeAsync((async) {
        // Attempts that take a while to fail, like a host that's asleep.
        void slowHostAway() => when(connection.connect(any, any)).thenAnswer(
            (_) => Future<Socket>.delayed(const Duration(seconds: 10),
                () => throw const SocketException('timed out')));

        // How long, from the drop, until it gives up in the foreground?
        client.connect(_address);
        async.flushMicrotasks();
        slowHostAway();
        currentOnDone()?.call();
        final start = async.elapsed;
        while (client.reconnecting.value) {
          async.elapse(const Duration(seconds: 1));
        }
        final giveUp = async.elapsed - start;
        message.value.shouldBe('Could not reconnect to server.');

        // Again, going to the background during that last attempt.
        message.value = '';
        hostComesBack();
        client.connect(_address);
        async.flushMicrotasks();
        slowHostAway();
        currentOnDone()?.call();
        async.elapse(giveUp - const Duration(seconds: 5));
        inBackground = true;
        async.elapse(const Duration(minutes: 1));

        message.value.shouldNotBe('Could not reconnect to server.');
        verify(network.clientDisconnectedWhileInBackground = true);
      });
    });

    test('a device that has since started hosting doesn\'t look for its '
        'old host on resume', () {
      fakeAsync((async) {
        // Left over from playing: reconnect-on-startup is still set.
        settings.server.value = true;
        client.verifyConnectionAfterResume(_address);
        client.reconnect(_address);
        async.elapse(const Duration(seconds: 20));
        client.reconnecting.value.shouldBeFalse();
        verifyNever(connection.connect(any, any));
      });
    });

    test('gives up after five minutes with a retry-able error', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        hostGoesAway();
        currentOnDone()?.call();

        async.elapse(const Duration(minutes: 4));
        client.reconnecting.value.shouldBeTrue();
        async.elapse(const Duration(minutes: 2));
        client.reconnecting.value.shouldBeFalse();
        message.value.shouldBe('Could not reconnect to server.');

        clearInteractions(connection);
        async.elapse(const Duration(minutes: 5));
        verifyNever(connection.connect(any, any));
      });
    });

    test('closing the banner stops the retries', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        hostGoesAway();
        currentOnDone()?.call();
        async.elapse(const Duration(seconds: 3));

        client.stopReconnecting();
        client.reconnecting.value.shouldBeFalse();
        clearInteractions(connection);
        hostComesBack();
        async.elapse(const Duration(minutes: 1));
        verifyNever(connection.connect(any, any));
      });
    });

    test('a manual connect while retrying takes over and stops the retries',
        () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        hostGoesAway();
        currentOnDone()?.call();
        async.elapse(const Duration(seconds: 3));

        hostComesBack();
        // The settings screen saves the typed address, then connects.
        when(settings.lastKnownConnection).thenReturn('10.0.0.2');
        client.connect('10.0.0.2'); // a different host
        async.flushMicrotasks();
        client.reconnecting.value.shouldBeFalse();
        settings.client.value.shouldBe(ClientState.connected);

        // Well past the next scheduled retry (2s, then 3s), but short of the
        // ping watchdog, since this mock host never answers pings.
        clearInteractions(connection);
        async.elapse(const Duration(seconds: 10));
        verifyNever(connection.connect(any, any));
      });
    });

    test('resume while a connect is already under way does nothing', () {
      fakeAsync((async) {
        settings.client.value = ClientState.connecting;
        client.verifyConnectionAfterResume(_address);
        async.flushMicrotasks();
        verifyNever(connection.connect(any, any));
      });
    });

    test('resume while already reconnecting does not start another attempt',
        () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        hostGoesAway();
        currentOnDone()?.call();
        clearInteractions(connection);

        client.verifyConnectionAfterResume(_address);
        async.flushMicrotasks();
        verifyNever(connection.connect(any, any));
        client.stopReconnecting();
      });
    });

    test('closing the banner during an attempt cancels that attempt', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        // The next attempt hangs until cancelled.
        final hanging = Completer<Socket>();
        when(connection.connect(any, any)).thenAnswer((_) => hanging.future);
        when(connection.cancelConnect()).thenAnswer((_) {
          hanging.completeError(const SocketException('cancelled'));
        });
        currentOnDone()?.call();
        async.elapse(const Duration(seconds: 2)); // first attempt starts
        settings.client.value.shouldBe(ClientState.connecting);

        client.stopReconnecting();
        async.flushMicrotasks();

        verify(connection.cancelConnect()).called(1);
        settings.client.value.shouldBe(ClientState.disconnected);
        client.reconnecting.value.shouldBeFalse();
      });
    });

    test('a drop with no saved host reports the loss instead of retrying', () {
      fakeAsync((async) {
        client.connect(_address);
        async.flushMicrotasks();
        when(settings.lastKnownConnection).thenReturn('');
        currentOnDone()?.call();

        client.reconnecting.value.shouldBeFalse();
        message.value.shouldBe('Lost connection to server');
      });
    });

    test('resume when disconnected connects right away', () {
      fakeAsync((async) {
        client.verifyConnectionAfterResume(_address);
        async.flushMicrotasks();

        verify(connection.connect(any, any)).called(1);
      });
    });
  });
}

void Function() _overridePrint(void Function() testFn) => () {
      var spec = ZoneSpecification(print: (_, __, ___, String msg) {
        _log.add(msg);
      });
      return Zone.current.fork(specification: spec).run<void>(testFn);
    };
