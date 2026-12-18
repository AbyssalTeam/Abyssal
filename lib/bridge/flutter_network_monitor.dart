import 'dart:async';

import 'package:abyssal/engine.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

/// connectivity_plus (v6) → NetworkState del motor.
NetworkState mapConnectivity(List<ConnectivityResult> r) {
  if (r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet)) return NetworkState.wifi;
  if (r.contains(ConnectivityResult.mobile)) return NetworkState.cellular;
  if (r.isEmpty || r.every((x) => x == ConnectivityResult.none)) return NetworkState.offline;
  return NetworkState.cellular; // VPN / bluetooth / other: se trata como conexión medida
}

/// Puente entre Flutter y el motor (el motor en sí no depende de Flutter).
class FlutterNetworkMonitor implements NetworkMonitor {
  FlutterNetworkMonitor._(this._state);

  NetworkState _state;
  final _ctrl = StreamController<NetworkState>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _sub;

  static Future<FlutterNetworkMonitor> create() async {
    final m = FlutterNetworkMonitor._(mapConnectivity(await Connectivity().checkConnectivity()));
    m._sub = Connectivity().onConnectivityChanged.listen((r) {
      final s = mapConnectivity(r);
      if (s != m._state) {
        m._state = s;
        m._ctrl.add(s);
      }
    });
    return m;
  }

  @override
  NetworkState get current => _state;

  @override
  Stream<NetworkState> get changes => _ctrl.stream;

  Future<void> dispose() async {
    await _sub?.cancel();
    await _ctrl.close();
  }
}
