import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/services/network/network_info.dart';
import 'package:network_info_plus/network_info_plus.dart';

class _NoNetworkManager implements Connectivity {
  bool listened = false;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      throw Exception('NetworkManager is not available');

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged {
    listened = true;
    return const Stream.empty();
  }
}

// As without a D-Bus system bus: the returned future fails and a second error
// is raised that no caller holds.
Future<T> _failTwice<T>() async {
  unawaited(Future<void>.error(Exception('stray error')));
  throw Exception('no system bus');
}

class _NoSystemBus extends _NoNetworkManager {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() => _failTwice();
}

class _NoSystemBusInfo extends Fake implements NetworkInfo {
  int calls = 0;

  @override
  Future<String?> getWifiIP() {
    calls++;
    return _failTwice();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('does not listen on Linux when NetworkManager is missing', () async {
    final connectivity = _NoNetworkManager();

    NetworkInformation(connectivity: connectivity, isLinux: true);
    await pumpEventQueue();

    expect(connectivity.listened, isFalse);
  });

  test('lets no error escape on Linux without a system bus', () async {
    final connectivity = _NoSystemBus();
    final info = _NoSystemBusInfo();

    final network = NetworkInformation(
        connectivity: connectivity, networkInfo: info, isLinux: true);
    await pumpEventQueue();
    await network.initNetworkInfo();
    await pumpEventQueue();

    // An escaped error would fail this test.
    expect(connectivity.listened, isFalse);
    expect(info.calls, greaterThan(0));
  });

  test('listens without checking first on other platforms', () {
    final connectivity = _NoNetworkManager();

    NetworkInformation(connectivity: connectivity, isLinux: false);

    expect(connectivity.listened, isTrue);
  });
}
