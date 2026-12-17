import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the macOS host process responsive while the game server runs.
///
/// While active, the app holds an `NSProcessInfo` activity that opts out of
/// App Nap and idle system sleep (the display may still sleep). Without it a
/// covered or minimised host window can be throttled until clients time out,
/// and an idle laptop can sleep and take the server with it.
///
/// All methods are no-ops on non-macOS platforms.
class MacOsHostingActivity {
  static const _channel = MethodChannel(
    'com.tarmslitaren.frosthaven_assistant/hosting_activity',
  );

  /// Whether this platform holds the activity. Replaceable in tests, which
  /// run on hosts (including Linux CI) that are not macOS.
  @visibleForTesting
  static bool Function() isSupported = () => !kIsWeb && Platform.isMacOS;

  static Future<void> start() async {
    if (!isSupported()) return;
    await _channel.invokeMethod<void>('start');
  }

  static Future<void> stop() async {
    if (!isSupported()) return;
    await _channel.invokeMethod<void>('stop');
  }
}
