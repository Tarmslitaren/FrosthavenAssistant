import 'dart:developer';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:frosthaven_assistant/Resource/enums.dart';
import 'package:frosthaven_assistant/Resource/settings.dart';
import 'package:frosthaven_assistant/Resource/ui_utils.dart';
import 'package:frosthaven_assistant/services/android_foreground_service.dart';
import 'package:frosthaven_assistant/services/macos_hosting_activity.dart';
import 'package:frosthaven_assistant/services/network/client.dart';
import 'package:frosthaven_assistant/services/network/network.dart';
import 'package:frosthaven_assistant/services/service_locator.dart';
import 'package:override_text_scale_factor/override_text_scale_factor.dart';
import 'package:window_manager/window_manager.dart';

import 'Layout/main_scaffold.dart';
import 'Model/campaign.dart';
import 'main.dart';

class DataLoadedNotification extends Notification {
  // ignore: prefer-match-file-name, companion type for MainState in same file
  final CampaignModel data;

  const DataLoadedNotification({required this.data});
}

class MainState extends State<MyHomePage>
    with WindowListener, WidgetsBindingObserver {
  late final Network _network;
  late final Settings _settings;
  late final Client _client;

  // Set when the app really went to the background (paused), as opposed to
  // just inactive (e.g. Control Center on iPad), which suspends nothing.
  bool _wasPaused = false;

  @override
  void dispose() {
    _settings.powerMode.removeListener(_applyWakelock);
    if (_hostKeepAliveSupported) {
      _settings.server.removeListener(_onServerChanged);
    }
    MacOsHostingActivity.stop().ignore(); // no-op off macOS
    if (!kIsWeb &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      windowManager.removeListener(this);
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Holds the screen awake unless the user has opted into reduce-power mode,
  /// in which case the normal system dim-then-sleep timer applies.
  ///
  /// Called on start, on resume, and whenever the setting changes, so toggling
  /// it takes effect without a restart.
  void _restoreBrightnessIfDimmed() {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS || Platform.isMacOS ||
        Platform.isWindows)) {
      return;
    }
    if (!isDimmed.value) return;
    ScreenBrightness.instance.resetApplicationScreenBrightness().ignore();
    isDimmed.value = false;
  }

  // defaultTargetPlatform rather than Platform: tests run on a desktop host
  // but target mobile behaviour.
  bool get _isDesktop =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  // Platforms that keep a host alive while serving: Android's foreground
  // service, macOS's App Nap opt-out.
  bool get _hostKeepAliveSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.macOS);

  void _applyWakelock() {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) {
      return;
    }
    // Only the top tier releases the wakelock. `dimWhenIdle` deliberately keeps
    // holding it — dimming while staying awake is the whole point of that tier.
    if (_settings.powerMode.value == PowerMode.reducePower) {
      WakelockPlus.disable().ignore();
    } else {
      WakelockPlus.enable().ignore();
    }
  }

  void _onServerChanged() {
    if (_settings.server.value) {
      AndroidForegroundService.start();
      MacOsHostingActivity.start().ignore();
    } else {
      AndroidForegroundService.stop();
      MacOsHostingActivity.stop().ignore();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        //this happens all the time on pc, disable this for pc.
        _network.appInBackground = false;
        log("app in resumed");
        if (_wasPaused) {
          _wasPaused = false;
          // iOS suspends a backgrounded app and may reclaim its listening
          // socket. Android hosting keeps a foreground service; desktop
          // apps are never suspended.
          if (defaultTargetPlatform == TargetPlatform.iOS &&
              _settings.server.value) {
            log("host returned from background; reopening server listener");
            _network.server.reopenListener().ignore();
          }
        }
        _applyWakelock();
        rebuildAllChildren(
            context); //might be a bit performance heavy, but ensures app state visually up to date with server.
        if (_network.clientDisconnectedWhileInBackground) {
          log("client was disconnected in background so try reconnect");
          _network.clientDisconnectedWhileInBackground = false;
          _client.reconnect(_settings.lastKnownConnection);
        } else if (_settings.connectClientOnStartup) {
          // Don't blindly reconnect: a healthy connection would be torn down.
          _client.verifyConnectionAfterResume(_settings.lastKnownConnection);
        }
        break;
      case AppLifecycleState.inactive: //goes background but still alive.
        //save client state. if somehow disconnected while in background (wifi strangled etc.), reconnect on resume
        log("app in inactive");
        // On desktop, inactive just means another window has focus: the
        // process and its sockets keep running normally, so keep pinging.
        // Treating it as background would pause the host's keepalive and the
        // client watchdog every time the user switches windows.
        if (!_isDesktop) {
          _network.appInBackground = true;
        }
        break;
      case AppLifecycleState.paused:
        log("app in paused");
        _wasPaused = true;
        // Belt and braces: the brightness plugin resets on resign-active, but a
        // jetsam kill can skip that and UIScreen.brightness is the real system
        // slider — a leaked dim value would outlive the app.
        _restoreBrightnessIfDimmed();
        // Drop decoded images that nothing is currently displaying. Reduces the
        // chance iOS reclaims memory from a backgrounded app, which would force
        // a cold relaunch and a full asset re-decode.
        // Not clearLiveImages(): those are still referenced by the mounted
        // tree, so clearing them only forces a re-decode on resume.
        PaintingBinding.instance.imageCache.clear();
        break;
      case AppLifecycleState.detached:
        log("app in detached");
        //means shut down. save client state here. and try connect at startup if so.
        if (_settings.client.value == ClientState.connected) {
          log("client was disconnected in background so try reconnect on restart");
          _network.clientDisconnectedWhileInBackground = true;
          _settings.connectClientOnStartup = true;
          _settings.saveToDisk();
          _network.appInBackground = true;
        }
        break;
      case AppLifecycleState.hidden:
        // no need to handle this case afaik
        break;
    }
  }

  void rebuildAllChildren(BuildContext context) {
    void rebuild(Element el) {
      el.markNeedsBuild();
      el.visitChildren(rebuild);
    }

    (context as Element).visitChildren(rebuild);
  }

  @override
  void initState() {
    _network = getIt<Network>();
    _settings = getIt<Settings>();
    _client = getIt<Client>();
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    if (_hostKeepAliveSupported) {
      _settings.server.addListener(_onServerChanged);
    }

    if (!kIsWeb &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      windowManager.addListener(this);
    }

    _applyWakelock();
    _settings.powerMode.addListener(_applyWakelock);

    if (Platform.isAndroid || Platform.isIOS) {
      KeyboardVisibilityController().onChange.listen((bool visible) {
        if (kDebugMode) {
          print("keyboard visible $visible");
        }
        if (!visible && _settings.fullScreen.value) {
          _settings.setFullscreen(true);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return const OverrideTextScaleFactor(child: MainScaffold());
  }

  @override
  void onWindowFocus() {
    setState(() {});
  }
}
