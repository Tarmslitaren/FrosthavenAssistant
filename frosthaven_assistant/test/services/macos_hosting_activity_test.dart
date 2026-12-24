import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/services/macos_hosting_activity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel =
      MethodChannel('com.tarmslitaren.frosthaven_assistant/hosting_activity');
  final calls = <String>[];
  final originalIsSupported = MacOsHostingActivity.isSupported;

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
  });

  tearDown(() {
    MacOsHostingActivity.isSupported = originalIsSupported;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('on macOS, start and stop reach the native side', () async {
    MacOsHostingActivity.isSupported = () => true;

    await MacOsHostingActivity.start();
    await MacOsHostingActivity.stop();

    expect(calls, ['start', 'stop']);
  });

  test('elsewhere, start and stop do nothing', () async {
    MacOsHostingActivity.isSupported = () => false;

    await MacOsHostingActivity.start();
    await MacOsHostingActivity.stop();

    expect(calls, isEmpty);
  });
}
