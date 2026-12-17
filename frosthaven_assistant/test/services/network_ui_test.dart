// ignore_for_file: missing-test-assertion

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

  setUp(() {
    settings = MockSettings();
    network = MockNetwork();
    final communication = MockCommunication();
    when(settings.locale).thenReturn(ValueNotifier<String>('en'));
    when(settings.client)
        .thenReturn(ValueNotifier<ClientState>(ClientState.disconnected));
    when(network.networkMessage).thenReturn(ValueNotifier<String>(''));
    when(network.networkMessageIsError).thenReturn(ValueNotifier<bool>(false));
    client = Client(
      gameState: GameState(communication: communication),
      communication: communication,
      connection: MockConnection(),
      network: network,
      settings: settings,
    );
  });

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
}
