import 'dart:async';

enum NetworkState { offline, cellular, wifi }

extension NetworkStateX on NetworkState {
  bool get isOnline => this != NetworkState.offline;
}

/// La app (Flutter) implementa esto con connectivity_plus; el motor no depende de Flutter.
abstract class NetworkMonitor {
  NetworkState get current;
  Stream<NetworkState> get changes;
}

/// Implementación manual (tests, CLI, o la app llamando a `set`).
class ManualNetworkMonitor implements NetworkMonitor {
  NetworkState _state;
  final _ctrl = StreamController<NetworkState>.broadcast();
  ManualNetworkMonitor([this._state = NetworkState.wifi]);

  @override
  NetworkState get current => _state;
  @override
  Stream<NetworkState> get changes => _ctrl.stream;

  void set(NetworkState s) {
    if (s == _state) return;
    _state = s;
    _ctrl.add(s);
  }

  Future<void> dispose() => _ctrl.close();
}
