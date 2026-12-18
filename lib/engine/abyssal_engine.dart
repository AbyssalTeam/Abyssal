import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:abyssal/engine/adapters/atom_youtube_adapter.dart';
import 'package:abyssal/engine/adapters/dynamic_extractor_adapter.dart';
import 'package:abyssal/engine/adapters/extractor_spec.dart';
import 'package:abyssal/engine/adapters/html_comics_adapter.dart';
import 'package:abyssal/engine/adapters/json_listing_adapter.dart';
import 'package:abyssal/engine/adapters/rss_adapter.dart';
import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/clock.dart';
import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/core/http_gateway.dart';
import 'package:abyssal/engine/core/network.dart';
import 'package:abyssal/engine/default_sources.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';
import 'package:abyssal/engine/storage/offline_vault_manager.dart';
import 'package:abyssal/engine/stream/flat_stream_mixer.dart';
import 'package:abyssal/engine/stream/preference_model.dart';
import 'package:abyssal/engine/telemetry/session_tracker.dart';

class EngineDirs {
  /// Datos persistentes (estado, Bóveda). En Flutter: getApplicationDocumentsDirectory().
  final Directory data;

  /// Datos purgables (caché Wi-Fi). En Flutter: getTemporaryDirectory().
  final Directory cache;
  const EngineDirs({required this.data, required this.cache});
}

/// Raíz de composición del motor. La UI SOLO habla con esta clase (y con los tipos de `models/`,
/// `stream/` y `resolver/` que expone): nunca hace red ni parsing.
class AbyssalEngine {
  final HttpGateway http;
  final EngineDirs dirs;
  final NetworkMonitor? network;
  final Clock clock;
  final EngineLogger log;

  late final SessionTracker tracker;
  late final AdapterRegistry registry;
  late final MediaResolver resolver;
  late final FlatStreamMixer mixer;
  late final OfflineVaultManager vault;
  late final DynamicExtractorAdapter dynamicExtractor;

  final List<SourceDescriptor> _sources = [];
  final Map<String, AbyssalItem> _likes = {};
  List<AbyssalItem> _recent = [];
  StreamSubscription<NetworkState>? _netSub;
  StreamSubscription<RefillRequest>? _refillSub;
  bool _refreshing = false;
  bool _started = false;
  bool _disposed = false;
  final _refreshCtrl = StreamController<bool>.broadcast();

  AbyssalEngine({
    required this.http,
    required this.dirs,
    this.network,
    this.clock = const SystemClock(),
    this.log = const NullLogger(),
    Random? random,
    VaultConfig? vaultConfig,
    SessionConfig sessionConfig = const SessionConfig(),
    MixerConfig mixerConfig = const MixerConfig(),
  }) {
    tracker = SessionTracker(clock: clock, config: sessionConfig, log: log);
    registry = AdapterRegistry(http: http, log: log, clock: clock, sink: tracker);
    resolver = MediaResolver(http: http, log: log);
    mixer = FlatStreamMixer(clock: clock, random: random, config: mixerConfig, log: log, network: network?.current ?? NetworkState.wifi);
    vault = OfflineVaultManager(
      http: http,
      clock: clock,
      log: log,
      config: vaultConfig ?? VaultConfig(cacheDir: Directory('${dirs.cache.path}/feed_cache'), vaultDir: Directory('${dirs.data.path}/vault')),
    );
    dynamicExtractor = DynamicExtractorAdapter();
    for (final a in <SourceAdapter>[
      const JsonListingAdapter(),
      const AtomYoutubeAdapter(),
      const RssAdapter(),
      const HtmlComicsAdapter(),
      dynamicExtractor,
    ]) {
      registry.register(a);
    }
  }

  File get _stateFile => File('${dirs.data.path}/engine_state.json');

  /// Ejecuta una tarea en segundo plano sin que un error suyo quede sin capturar (ni tras `dispose`).
  void _bg(String tag, Future<void> Function() job) {
    if (_disposed) return;
    unawaited(() async {
      try {
        await job();
      } catch (e, st) {
        log.log(LogLevel.error, tag, 'tarea en segundo plano falló: $e\n$st');
      }
    }());
  }

  // ───────────────────────── ciclo de vida ─────────────────────────
  Future<void> init() async {
    await dirs.data.create(recursive: true);
    await dirs.cache.create(recursive: true);
    await vault.init();
    await _loadState();
    if (_sources.isEmpty) {
      _sources.addAll(DefaultSources.all());
      log.log(LogLevel.info, 'ENGINE', 'primera ejecución: ${_sources.length} fuentes por defecto');
    }
    // contenido inmediato: lo último visto + la Bóveda (así el feed arranca aunque no haya red)
    final seed = <AbyssalItem>[...vault.vaultedItems(), ..._recent.map(vault.decorate)];
    if (seed.isNotEmpty) mixer.ingest('seed', seed);

    final net = network;
    if (net != null) {
      mixer.setNetwork(net.current);
      _netSub = net.changes.listen((s) {
        mixer.setNetwork(s);
        if (s.isOnline) _bg('ENGINE', refreshAll);
      });
    }
    _refillSub = mixer.refillRequests.listen((_) => _bg('ENGINE', refreshAll));
    for (final s in _sources) {
      mixer.setSourceWeight(s.id, s.weight);
    }
    tracker.start();
    _started = true;
    log.log(LogLevel.info, 'ENGINE', 'init OK · ${_sources.length} fuentes · bóveda ${vault.stats().vaultItems} items');
  }

  bool get isRefreshing => _refreshing;
  Stream<bool> get refreshing => _refreshCtrl.stream;

  Future<void> dispose() async {
    await _netSub?.cancel();
    await _refillSub?.cancel();
    await save();
    _disposed = true;
    await _refreshCtrl.close();
    await tracker.dispose();
    await mixer.dispose();
  }

  // ───────────────────────── estado ─────────────────────────
  Future<void> _loadState() async {
    if (!await _stateFile.exists()) return;
    try {
      final j = jsonDecode(await _stateFile.readAsString()) as Map<String, dynamic>;
      _sources
        ..clear()
        ..addAll(((j['sources'] as List?) ?? const []).map((e) => SourceDescriptor.fromJson(Map<String, dynamic>.from(e as Map))));
      if (j['mixer'] is Map) mixer.restore(Map<String, dynamic>.from(j['mixer'] as Map));
      if (j['tracker'] is Map) tracker.restore(Map<String, dynamic>.from(j['tracker'] as Map));
      for (final e in ((j['likes'] as List?) ?? const [])) {
        final it = AbyssalItem.fromJson(Map<String, dynamic>.from(e as Map));
        _likes[it.id] = it;
      }
      _recent = ((j['recent'] as List?) ?? const []).map((e) => AbyssalItem.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      for (final s in ((j['specs'] as List?) ?? const [])) {
        final errs = dynamicExtractor.addSpec(ExtractorSpec.fromJson(Map<String, dynamic>.from(s as Map)));
        if (errs.isNotEmpty) log.log(LogLevel.warn, 'ENGINE', 'receta descartada: ${errs.join('; ')}');
      }
    } catch (e) {
      log.log(LogLevel.error, 'ENGINE', 'estado ilegible, se ignora: $e');
    }
  }

  Map<String, dynamic> _stateJson() => {
        'v': 1,
        'sources': _sources.map((s) => s.toJson()).toList(),
        'mixer': mixer.toJson(),
        'tracker': tracker.toJson(),
        'likes': _likes.values.map((i) => i.toJson()).toList(),
        'recent': _recent.take(200).map((i) => i.toJson()).toList(),
        'specs': dynamicExtractor.specs.map((s) => s.toJson()).toList(),
      };

  Future<void> _saveTail = Future<void>.value();

  /// Guarda el estado. Las escrituras se ENCADENAN (nunca dos a la vez sobre el mismo archivo).
  Future<void> save() {
    if (_disposed) return Future<void>.value();
    final next = _saveTail.then((_) async {
      final tmp = File('${_stateFile.path}.tmp');
      await tmp.writeAsString(jsonEncode(_stateJson()));
      await tmp.rename(_stateFile.path);
    });
    _saveTail = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  // ───────────────────────── fuentes ─────────────────────────
  List<SourceDescriptor> get sources => List.unmodifiable(_sources);
  Stream<FlatFeedSnapshot> get feed => mixer.snapshots;
  FlatFeedSnapshot get snapshot => mixer.snapshot;

  /// Pega cualquier enlace: se detecta el conector, se valida con una consulta real y se añade.
  Future<DetectionResult> addSource(String raw) async {
    final res = await registry.detect(raw);
    for (final a in res.attempts) {
      log.log(LogLevel.info, 'DETECT', a.toString());
    }
    if (!res.found) return res;
    final d = res.descriptor!;
    if (_sources.any((s) => s.endpoint == d.endpoint && s.adapterId == d.adapterId)) return res;
    _sources.add(d);
    mixer.setSourceWeight(d.id, d.weight);
    mixer.ingest(d.id, res.result!.items.map(vault.decorate));
    await save();
    return res;
  }

  /// Añade un descriptor ya conocido (p. ej. un preset) sin repetir la autodetección.
  Future<bool> addSourceDescriptor(SourceDescriptor d) async {
    if (_sources.any((s) => s.endpoint == d.endpoint && s.adapterId == d.adapterId)) return false;
    _sources.add(d);
    mixer.setSourceWeight(d.id, d.weight);
    await save();
    return true;
  }

  Future<void> removeSource(String id) async {
    _sources.removeWhere((s) => s.id == id);
    mixer.removeSource(id);
    await save();
  }

  Future<void> setSourceEnabled(String id, bool enabled) async {
    final i = _sources.indexWhere((s) => s.id == id);
    if (i < 0) return;
    _sources[i] = _sources[i].copyWith(enabled: enabled);
    await save();
  }

  Future<void> setSourceWeight(String id, double weight) async {
    final i = _sources.indexWhere((s) => s.id == id);
    if (i < 0) return;
    _sources[i] = _sources[i].copyWith(weight: weight);
    mixer.setSourceWeight(id, weight);
    await save();
  }

  /// Añade una receta al extractor dinámico (devuelve errores de validación; vacío = aceptada).
  List<String> addExtractorSpec(ExtractorSpec spec) {
    final errs = dynamicExtractor.addSpec(spec);
    if (errs.isEmpty) _bg('ENGINE', save);
    return errs;
  }

  // ───────────────────────── refresco ─────────────────────────
  /// Consulta todas las fuentes activas en paralelo, mezcla en el feed plano y cachea (solo Wi-Fi).
  Future<int> refreshAll() async {
    if (_refreshing || _disposed) return 0;
    if (!(network?.current ?? NetworkState.wifi).isOnline) return 0;
    _refreshing = true;
    if (!_refreshCtrl.isClosed) _refreshCtrl.add(true);
    try {
      final active = _sources.where((s) => s.enabled).toList();
      final results = await Future.wait(active.map((s) async => MapEntry(s, await registry.fetch(s))));
      var total = 0;
      final fresh = <AbyssalItem>[];
      if (_disposed) return 0;
      for (final e in results) {
        final items = e.value.items.map(vault.decorate).toList();
        total += mixer.ingest(e.key.id, items);
        fresh.addAll(items);
      }
      _recent = [...fresh, ..._recent].take(200).toList();
      await save();
      final net = network?.current ?? NetworkState.wifi;
      if (net == NetworkState.wifi) _bg('CACHE', () => _cacheAndMark(fresh.take(24).toList(), net));
      log.log(LogLevel.info, 'ENGINE', 'refreshAll: +$total nuevos de ${active.length} fuentes');
      return total;
    } finally {
      _refreshing = false;
      if (!_refreshCtrl.isClosed) _refreshCtrl.add(false);
    }
  }

  Future<void> _cacheAndMark(List<AbyssalItem> items, NetworkState net) async {
    for (final it in items) {
      if (_disposed) return;
      final ok = await vault.cacheItem(it, net);
      if (ok) mixer.updateItem(vault.decorate(it));
    }
  }

  // ───────────────────────── lector ─────────────────────────
  AbyssalItem? itemAt(int index) {
    final entries = mixer.snapshot.entries;
    if (index < 0 || index >= entries.length) return null;
    final e = entries[index];
    return e is ItemEntry ? e.item : null;
  }

  /// La UI llama a esto cuando cambia la página visible.
  void onVisible(int index, {Duration? dwellOfPrevious}) {
    tracker.onItemViewed(index);
    mixer.updateCursor(index);
    if (!(network?.current ?? NetworkState.wifi).isOnline) return;
    final it = itemAt(index);
    if (it != null) {
      for (var i = index; i < index + 4; i++) {
        final x = itemAt(i);
        if (x != null && MediaResolver.needsEnrich(x)) _bg('RESOLVE', () async => resolveItem(x));
      }
    }
  }

  /// Mira dentro del enlace (vídeo/embed/páginas de capítulo/miniatura) y actualiza el feed en su sitio.
  Future<AbyssalItem> resolveItem(AbyssalItem item) async {
    final out = await resolver.enrich(item);
    final dec = vault.decorate(out);
    if (!identical(out, item)) mixer.updateItem(dec);
    return dec;
  }

  PlaybackPlan playbackFor(AbyssalItem item) => resolver.planFor(item);

  // ───────────────────────── interacción ─────────────────────────
  bool isLiked(String id) => _likes.containsKey(id);
  List<AbyssalItem> get liked => _likes.values.toList();

  Future<void> like(AbyssalItem item) async {
    if (_likes.containsKey(item.id)) {
      _likes.remove(item.id);
      mixer.recordInteraction(item, Interaction.unlike);
    } else {
      _likes[item.id] = item;
      mixer.recordInteraction(item, Interaction.like);
    }
    await save();
  }

  void skip(AbyssalItem item, {Duration? dwell}) => mixer.recordInteraction(item, Interaction.skip, dwell: dwell);
  void opened(AbyssalItem item) => mixer.recordInteraction(item, Interaction.open);
  void viewed(AbyssalItem item, Duration dwell) => mixer.recordInteraction(item, Interaction.view, dwell: dwell);

  /// Descarga COMPLETA a la Bóveda. Actualiza el item en el feed sin mover el scroll.
  Future<VaultResult> vaultItem(AbyssalItem item, {void Function(VaultProgress)? onProgress}) async {
    final r = await vault.vaultItem(item, onProgress: onProgress);
    if (r.status != VaultStatus.failed) {
      mixer.updateItem(r.item);
      mixer.recordInteraction(item, Interaction.vault);
    }
    return r;
  }

  Future<void> unvault(AbyssalItem item) async {
    await vault.unvault(item.id);
    mixer.updateItem(vault.decorate(item));
    mixer.recordInteraction(item, Interaction.unvault);
  }

  // ───────────────────────── copia de seguridad (.json) ─────────────────────────
  /// Fuentes + preferencias + me gusta + metadatos de la Bóveda, en un solo JSON legible.
  String exportBackup() => const JsonEncoder.withIndent('  ').convert({
        'format': 'abyssal-backup',
        'version': 1,
        'exportedAt': clock.now().toIso8601String(),
        'sources': _sources.map((s) => s.toJson()).toList(),
        'mixer': mixer.toJson(),
        'likes': _likes.values.map((i) => i.toJson()).toList(),
        'specs': dynamicExtractor.specs.map((s) => s.toJson()).toList(),
        ...vault.exportVault(),
      });

  /// Fusiona sin duplicar ids. Con `rehydrate` vuelve a descargar los recursos de la Bóveda.
  Future<ImportReport> importBackup(String json, {bool rehydrate = false}) async {
    final d = jsonDecode(json);
    if (d is! Map || d['format'] != 'abyssal-backup') throw const FormatException('No es un backup de Abyssal');
    for (final e in ((d['sources'] as List?) ?? const [])) {
      final s = SourceDescriptor.fromJson(Map<String, dynamic>.from(e as Map));
      if (!_sources.any((x) => x.id == s.id || (x.endpoint == s.endpoint && x.adapterId == s.adapterId))) {
        _sources.add(s);
        mixer.setSourceWeight(s.id, s.weight);
      }
    }
    for (final e in ((d['likes'] as List?) ?? const [])) {
      final it = AbyssalItem.fromJson(Map<String, dynamic>.from(e as Map));
      _likes.putIfAbsent(it.id, () => it);
    }
    final rep = await vault.importVault(Map<String, dynamic>.from(d), rehydrate: rehydrate);
    await save();
    return rep;
  }

  bool get started => _started;
}
