import 'dart:async';

import 'package:abyssal/engine.dart';

/// Envuelve el monitor real y permite FORZAR un estado (p. ej. offline) para probar la transición
/// Online → Offline sin tocar el modo avión.
class OverridableNetworkMonitor implements NetworkMonitor {
  OverridableNetworkMonitor(this.inner) : _last = inner.current {
    _sub = inner.changes.listen((_) => _emitIfChanged());
  }

  final NetworkMonitor inner;
  NetworkState? _forced;
  NetworkState _last;
  final _ctrl = StreamController<NetworkState>.broadcast();
  StreamSubscription<NetworkState>? _sub;

  NetworkState? get forced => _forced;

  @override
  NetworkState get current => _forced ?? inner.current;

  @override
  Stream<NetworkState> get changes => _ctrl.stream;

  void force(NetworkState? state) {
    _forced = state;
    _emitIfChanged();
  }

  void _emitIfChanged() {
    final c = current;
    if (c != _last) {
      _last = c;
      _ctrl.add(c);
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    await _ctrl.close();
  }
}
