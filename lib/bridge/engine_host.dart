import 'dart:async';
import 'dart:io';

import 'package:abyssal/bridge/fanout_logger.dart';
import 'package:abyssal/bridge/flutter_network_monitor.dart';
import 'package:abyssal/bridge/overridable_network_monitor.dart';
import 'package:abyssal/engine.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Pegamento mínimo Flutter ↔ motor. La UI lee `entries` y llama a métodos de `engine`.
class EngineHost extends ChangeNotifier {
  final AbyssalEngine engine;
  final FanoutLogger logger;
  final OverridableNetworkMonitor network;
  final FlutterNetworkMonitor _real;
  FlatFeedSnapshot snapshot;
  StreamSubscription<FlatFeedSnapshot>? _sub;

  EngineHost._(this.engine, this.logger, this.network, this._real) : snapshot = engine.snapshot;

  List<FeedEntry> get entries => snapshot.entries;
  bool get forcedOffline => network.forced == NetworkState.offline;

  static Future<EngineHost> create({
    void Function(LogLevel level, String tag, String message)? forwardLog,
    bool refreshOnStart = true,
  }) async {
    final docs = await getApplicationDocumentsDirectory();
    final tmp = await getTemporaryDirectory();
    final real = await FlutterNetworkMonitor.create();
    final net = OverridableNetworkMonitor(real);
    final logger = FanoutLogger(forward: forwardLog);
    final engine = AbyssalEngine(
      http: DartIoHttpGateway(),
      network: net,
      log: logger,
      dirs: EngineDirs(data: Directory('${docs.path}/abyssal'), cache: Directory('${tmp.path}/abyssal')),
    );
    await engine.init();
    final host = EngineHost._(engine, logger, net, real);
    host._sub = engine.feed.listen((s) {
      host.snapshot = s;
      host.notifyListeners();
    });
    if (refreshOnStart) unawaited(engine.refreshAll());
    return host;
  }

  /// Vuelve a consultar todas las fuentes.
  Future<int> reload() => engine.refreshAll();

  /// Añade más entradas mezcladas al final del feed (sin tocar lo ya mostrado).
  int mix([int count = 12]) => engine.mixer.extend(count);

  void setForcedOffline(bool value) {
    network.force(value ? NetworkState.offline : null);
    notifyListeners();
  }

  Future<DetectionResult> addLink(String raw) => engine.addSource(raw);

  @override
  void dispose() {
    _sub?.cancel();
    network.dispose();
    _real.dispose();
    logger.dispose();
    engine.dispose();
    super.dispose();
  }
}
