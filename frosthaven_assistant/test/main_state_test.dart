import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:frosthaven_assistant/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/Resource/game_data.dart';
import 'package:frosthaven_assistant/Resource/state/game_state.dart';
import 'package:frosthaven_assistant/main.dart';
import 'package:frosthaven_assistant/main_state.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/services/macos_hosting_activity.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';

import 'command/test_helpers.dart';

void main() {
  setUpAll(() async {
    await setUpGame();
    loading.value = false;
  });

  setUp(() {
    getIt<GameState>().clearList();
    loading.value = false;
  });

  // Helper: pump a MyHomePage wrapped in the minimum required widget tree
  Future<void> pumpHomePage(WidgetTester tester) async {
    final originalOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = originalOnError);
    FlutterError.onError = ignoringOverflowErrors(FlutterError.onError);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: MyHomePage(title: 'Test'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    FlutterError.onError = originalOnError;
  }

  group('MainState build', () {
    testWidgets('MyHomePage renders without crashing',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      expect(find.byType(MyHomePage), findsOneWidget);
    });

    testWidgets('build renders OverrideTextScaleFactor as root widget',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      expect(find.byType(ValueListenableBuilder<int>), findsAtLeast(1));
    });
  });

  group('MainState lifecycle', () {
    // Lifecycle events are dispatched via the binding to all observers.
    // MainState registers itself as a WidgetsBindingObserver in initState,
    // so pumping MyHomePage ensures the observer is active.

    testWidgets('resumed sets appInBackground to false',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      getIt<Network>().appInBackground = true;

      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(getIt<Network>().appInBackground, false);
    });

    testWidgets('inactive sets appInBackground to true',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      getIt<Network>().appInBackground = false;

      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();

      expect(getIt<Network>().appInBackground, true);
    });

    testWidgets('paused does not change appInBackground',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      getIt<Network>().appInBackground = false;

      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(getIt<Network>().appInBackground, false);
    });

    testWidgets(
        'detached does not crash when client is not connected',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      // detached with disconnected client — just verify no exception
      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await tester.pump();
    });
  });

  group('MainState hosting', () {
    testWidgets('on desktop, switching windows does not count as background',
        (WidgetTester tester) async {
      await pumpHomePage(tester);
      getIt<Network>().appInBackground = false;

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump();
        expect(getIt<Network>().appInBackground, false);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('turning the server on and off holds and releases the macOS '
        'hosting activity', (WidgetTester tester) async {
      const channel = MethodChannel(
          'com.tarmslitaren.frosthaven_assistant/hosting_activity');
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      final originalIsSupported = MacOsHostingActivity.isSupported;
      MacOsHostingActivity.isSupported = () => true;
      addTearDown(() {
        MacOsHostingActivity.isSupported = originalIsSupported;
        messenger.setMockMethodCallHandler(channel, null);
      });

      await pumpHomePage(tester);
      final server = getIt<Settings>().server;
      server.value = true;
      await tester.pump();
      server.value = false;
      await tester.pump();

      expect(calls, ['start', 'stop']);
    });

    testWidgets('an iOS host returning from the background reopens its '
        'listener', (WidgetTester tester) async {
      await pumpHomePage(tester);
      // Starting a real server asks the wifi-info plugin for the address to
      // show, which has no implementation in tests. Not what this test is
      // about, so ignore that one error.
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exception is MissingPluginException) return;
        originalOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = originalOnError);
      final gameServer = getIt<Network>().server;
      await tester.runAsync(() async {
        // ignore: discarded_futures
        gameServer.startServerInternal('127.0.0.1', 0);
        for (var i = 0; i < 100 && gameServer.serverSocket == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      final before = gameServer.serverSocket;
      expect(before, isNotNull);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        // Control Center: inactive only, nothing is reopened.
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(gameServer.serverSocket, same(before));

        // Real background trip: paused, then back.
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
          if (gameServer.serverSocket != null &&
              !identical(gameServer.serverSocket, before)) {
            break;
          }
        }
        expect(gameServer.serverSocket, isNotNull);
        expect(gameServer.serverSocket, isNot(same(before)));
        expect(gameServer.serverSocket!.port, before!.port);
      } finally {
        debugDefaultTargetPlatformOverride = null;
        gameServer.stopServer(null);
        // Let the closing sockets report in (real I/O), then let the
        // server's status toasts run their course.
        for (var i = 0; i < 3; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(seconds: 5));
        }
      }
    });
  });

  group('DataLoadedNotification', () {
    test('can be constructed with campaign data', () {
      // Just verify the notification can be instantiated
      // (it carries data for notification dispatch)
      final notification = DataLoadedNotification(
        data: getIt<GameData>().modelData.value.values.first,
      );
      expect(notification, isNotNull);
    });
  });
}
