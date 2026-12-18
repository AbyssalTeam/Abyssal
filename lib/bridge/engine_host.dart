import 'dart:async';
import 'dart:io';

import 'package:abyssal/bridge/app_log_adapter.dart';
import 'package:abyssal/bridge/flutter_network_monitor.dart';
import 'package:abyssal/engine.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Pegamento mínimo Flutter ↔ motor: crea el motor con las carpetas de la app y expone el feed
/// como `ChangeNotifier`. La UI solo lee `entries` y llama a los métodos de `engine`.
///
///   final host = await EngineHost.create();
///   ListenableBuilder(listenable: host, builder: (_, __) => PageView.builder(
///     scrollDirection: Axis.vertical,
///     itemCount: host.entries.length,
///     onPageChanged: host.engine.onVisible,
///     itemBuilder: (_, i) => switch (host.entries[i]) {
///       ItemEntry e => MiTarjeta(e.item, plan: host.engine.playbackFor(e.item)),
///       MarkerEntry m => MiMarcador(m.label),     // 'Buceando...'
///     },
///   ));
class EngineHost extends ChangeNotifier {
  final AbyssalEngine engine;
  final FlutterNetworkMonitor network;
  FlatFeedSnapshot snapshot;
  StreamSubscription<FlatFeedSnapshot>? _sub;

  EngineHost._(this.engine, this.network) : snapshot = engine.snapshot;

  List<FeedEntry> get entries => snapshot.entries;
  bool get isOffline => snapshot.network == NetworkState.offline;

  static Future<EngineHost> create({bool refreshOnStart = true}) async {
    final docs = await getApplicationDocumentsDirectory();
    final tmp = await getTemporaryDirectory();
    final net = await FlutterNetworkMonitor.create();
    final engine = AbyssalEngine(
      http: DartIoHttpGateway(),
      network: net,
      log: const AppLogAdapter(),
      dirs: EngineDirs(data: Directory('${docs.path}/abyssal'), cache: Directory('${tmp.path}/abyssal')),
    );
    await engine.init();
    final host = EngineHost._(engine, net);
    host._sub = engine.feed.listen((s) {
      host.snapshot = s;
      host.notifyListeners();
    });
    if (refreshOnStart) unawaited(engine.refreshAll());
    return host;
  }

  @override
  void dispose() {
    _sub?.cancel();
    network.dispose();
    engine.dispose();
    super.dispose();
  }
}
