// ignore_for_file: missing-test-assertion

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Layout/main_scaffold.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/network/network_ui.dart';
import 'package:mockito/mockito.dart';

import 'client_test.mocks.dart';

void main() {
  late Client client;
  late MockSettings settings;
  late MockNetwork network;
  late GameState gameState;

  setUp(() {
    settings = MockSettings();
    network = MockNetwork();
    final communication = MockCommunication();
    when(settings.locale).thenReturn(ValueNotifier<String>('en'));
    when(settings.client)
        .thenReturn(ValueNotifier<ClientState>(ClientState.disconnected));
    when(network.networkMessage).thenReturn(ValueNotifier<String>(''));
    when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    gameState = GameState(communication: communication);
    client = Client(
      gameState: gameState,
      communication: communication,
      connection: MockConnection(),
      network: network,
      settings: settings,
    );
  });

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en')],
        home: Scaffold(
          body: NetworkUI(client: client, network: network, settings: settings),
        ),
      ));

  testWidgets('banner shows while reconnecting and hides when done',
      (tester) async {
    await pump(tester);
    expect(find.text('Lost connection to server. Reconnecting…'), findsNothing);

    client.reconnecting.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Lost connection to server. Reconnecting…'), findsOneWidget);

    client.reconnecting.value = false;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Lost connection to server. Reconnecting…'), findsNothing);
  });

  testWidgets('the X on the banner stops reconnecting', (tester) async {
    await pump(tester);
    client.reconnecting.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(client.isReconnecting, isFalse);
    expect(find.text('Lost connection to server. Reconnecting…'), findsNothing);
  });

  testWidgets('banner comes back if other code clears the snackbars',
      (tester) async {
    // The toast notifier clears all snackbars when it rebuilds, as it does
    // when the app returns to the foreground (rebuildAllChildren).
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: Stack(children: [
          ToastNotifier(gameState: gameState),
          NetworkUI(client: client, network: network, settings: settings),
        ]),
      ),
    ));
    client.reconnecting.value = true;
    await frames(tester);
    expect(find.text('Lost connection to server. Reconnecting…'), findsOneWidget);

    void rebuild(Element e) {
      e.markNeedsBuild();
      e.visitChildren(rebuild);
    }

    tester.element(find.byType(Scaffold)).visitChildren(rebuild);
    await tester.pump();
    await frames(tester);

    expect(client.isReconnecting, isTrue);
    expect(find.text('Lost connection to server. Reconnecting…'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget,
        reason: 'the way to stop retrying must not disappear');
  });

  testWidgets('a toast shown over the banner is followed by it again',
      (tester) async {
    await pump(tester);
    client.reconnecting.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // e.g. "Client error: Connection reset by peer" arriving afterwards.
    final messenger = tester.state<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger));
    messenger.clearSnackBars();
    messenger.showSnackBar(const SnackBar(
        content: Text('Client error'), duration: Duration(seconds: 2)));
    await frames(tester);
    expect(find.text('Client error'), findsOneWidget,
        reason: 'the error is shown, not wiped by the banner');

    await frames(tester); // the error's time is up
    await frames(tester);
    expect(find.text('Lost connection to server. Reconnecting…'), findsOneWidget);
  });

  testWidgets('the banner does not dismiss a game toast that is up',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: Stack(children: [
          ToastNotifier(gameState: gameState),
          NetworkUI(client: client, network: network, settings: settings),
        ]),
      ),
    ));
    // As a scenario's special rules or a round note would show it.
    (gameState.toastMessage as ValueNotifier<String>).value = 'RULE NOTE';
    await frames(tester);
    expect(find.text('RULE NOTE'), findsOneWidget);

    client.reconnecting.value = true;
    await frames(tester);
    client.reconnecting.value = false;
    await frames(tester);

    expect(gameState.toastMessage.value, 'RULE NOTE',
        reason: 'the scenario note must not be dismissed for good');
    expect(find.text('RULE NOTE'), findsOneWidget);
  });
}
