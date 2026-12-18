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

  // As in the app: the toast notifier, the network messages and the banner
  // all live in the game area's Stack.
  Future<void> pump(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en')],
        home: Scaffold(
          body: Stack(children: [
            const SizedBox.expand(), // the game list fills the area in the app
            ToastNotifier(gameState: gameState),
            NetworkUI(client: client, network: network, settings: settings),
            ReconnectBanner(client: client),
          ]),
        ),
      )).then((_) => frames(tester));

  const bannerText = 'Lost connection to server. Reconnecting…';

  ScaffoldMessengerState messenger(WidgetTester tester) =>
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger));

  testWidgets('banner shows while reconnecting and hides when done',
      (tester) async {
    await pump(tester);
    expect(find.text(bannerText), findsNothing);

    client.reconnecting.value = true;
    await tester.pump();
    expect(find.text(bannerText), findsOneWidget);

    client.reconnecting.value = false;
    await tester.pump();
    expect(find.text(bannerText), findsNothing);
    await frames(tester);
  });

  testWidgets('the X on the banner stops reconnecting', (tester) async {
    await pump(tester);
    client.reconnecting.value = true;
    await tester.pump();

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();

    expect(client.isReconnecting, isFalse);
    expect(find.text(bannerText), findsNothing);
    await frames(tester);
  });

  testWidgets('clearing toasts (as on every resume) leaves the banner up',
      (tester) async {
    await pump(tester);
    client.reconnecting.value = true;
    await frames(tester);

    void rebuild(Element e) {
      e.markNeedsBuild();
      e.visitChildren(rebuild);
    }

    tester.element(find.byType(Scaffold)).visitChildren(rebuild);
    messenger(tester).clearSnackBars();
    await frames(tester);

    expect(find.text(bannerText), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);
  });

  testWidgets('a sticky error toast neither hides the banner nor its X',
      (tester) async {
    await pump(tester);
    // A drop with a socket error: sticky error toast, then retrying.
    messenger(tester).showSnackBar(const SnackBar(
        content: Text('Client error'), duration: Duration(days: 1)));
    client.reconnecting.value = true;
    await frames(tester);
    expect(find.text('Client error'), findsOneWidget);
    expect(find.text(bannerText), findsOneWidget);

    // Another error, a resume: toasts cleared and shown again.
    messenger(tester).clearSnackBars();
    messenger(tester).showSnackBar(const SnackBar(
        content: Text('Client error 2'), duration: Duration(days: 1)));
    await frames(tester);
    expect(find.text(bannerText), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(client.isReconnecting, isFalse);

    // And it still comes back on the next drop.
    client.reconnecting.value = true;
    await tester.pump();
    expect(find.text(bannerText), findsOneWidget);
    await frames(tester);
  });

  testWidgets('on a small phone with large text the banner stays one line '
      'and its X stays reachable', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(3)),
          child: child!),
      home: Scaffold(
        body: Stack(children: [
          const SizedBox.expand(),
          ReconnectBanner(client: client),
        ]),
      ),
    ));
    client.reconnecting.value = true;
    await tester.pump();

    final banner = tester.getRect(find.ancestor(
        of: find.text(bannerText), matching: find.byType(Material)).first);
    expect(banner.height, lessThan(80), reason: 'one line, not a wall');
    expect(banner.width, lessThanOrEqualTo(320));
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(client.isReconnecting, isFalse);
  });

  testWidgets('the banner does not dismiss a game toast that is up',
      (tester) async {
    await pump(tester);
    // As a scenario's special rules or a round note would show it.
    (gameState.toastMessage as ValueNotifier<String>).value = 'RULE NOTE';
    await frames(tester);
    expect(find.text('RULE NOTE'), findsOneWidget);

    client.reconnecting.value = true;
    await frames(tester);
    expect(find.text(bannerText), findsOneWidget);
    client.reconnecting.value = false;
    await frames(tester);

    expect(gameState.toastMessage.value, 'RULE NOTE');
    expect(find.text('RULE NOTE'), findsOneWidget);
  });
}
