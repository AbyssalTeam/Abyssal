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
  StreamSubscription<bool>? _refreshSub;

  EngineHost._(this.engine, this.logger, this.network, this._real) : snapshot = engine.snapshot;

  List<FeedEntry> get entries => snapshot.entries;
  bool get forcedOffline => network.forced == NetworkState.offline;
  bool get isRefreshing => engine.isRefreshing;
  List<SourceDescriptor> get sources => engine.sources;
  List<AbyssalItem> get vaultedItems => engine.vault.vaultedItems();
  List<AbyssalItem> get likedOnlyItems =>
      engine.liked.where((i) => !engine.vault.isVaulted(i.id)).map(engine.vault.decorate).toList();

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
    host._refreshSub = engine.refreshing.listen((_) => host.notifyListeners());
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

  Future<DetectionResult> addLink(String raw) async {
    final res = await engine.addSource(raw);
    notifyListeners();
    return res;
  }

  Future<bool> addPreset(SourceDescriptor preset) async {
    final added = await engine.addSourceDescriptor(preset);
    if (!added) return false;
    notifyListeners();
    unawaited(reload());
    return true;
  }

  Future<void> setSourceEnabled(String id, bool enabled) async {
    await engine.setSourceEnabled(id, enabled);
    notifyListeners();
  }

  Future<void> removeSource(String id) async {
    await engine.removeSource(id);
    notifyListeners();
  }

  Future<AdapterResult> testSource(SourceDescriptor source) async {
    final res = await engine.registry.fetch(source);
    notifyListeners();
    return res;
  }

  Future<void> toggleLike(AbyssalItem item) async {
    await engine.like(item);
    notifyListeners();
  }

  Future<void> unvault(AbyssalItem item) async {
    await engine.unvault(item);
    notifyListeners();
  }

  String exportBackup() => engine.exportBackup();

  Future<ImportReport> importBackup(String json, {bool rehydrate = false}) async {
    final rep = await engine.importBackup(json, rehydrate: rehydrate);
    notifyListeners();
    return rep;
  }

  @override
  void dispose() {
    _sub?.cancel();
    _refreshSub?.cancel();
    network.dispose();
    _real.dispose();
    logger.dispose();
    engine.dispose();
    super.dispose();
  }
}
