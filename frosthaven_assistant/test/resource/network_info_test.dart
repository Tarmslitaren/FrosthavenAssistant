import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frosthaven_assistant/services/network/network_info.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('does not listen on Linux when NetworkManager is missing', () async {
    final connectivity = _NoNetworkManager();

    NetworkInformation(connectivity: connectivity, isLinux: true);
    await pumpEventQueue();

    expect(connectivity.listened, isFalse);
  });

  test('listens without checking first on other platforms', () {
    final connectivity = _NoNetworkManager();

    NetworkInformation(connectivity: connectivity, isLinux: false);

    expect(connectivity.listened, isTrue);
  });
}
