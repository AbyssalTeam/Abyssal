import 'dart:async';
import 'dart:math';

import 'package:abyssal/engine/core/clock.dart';
import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/core/network.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/stream/preference_model.dart';

enum MarkerKind { diving, surfacing, endOfPool }

/// Entrada del feed plano: o un item, o un marcador de estado ('Buceando...').
sealed class FeedEntry {
  const FeedEntry();
  String get key;
}

class ItemEntry extends FeedEntry {
  final AbyssalItem item;

  /// 1 la primera vez; >1 si el mezclador reciclará el item (solo en modo offline).
  final int occurrence;
  final bool recycled;
  const ItemEntry(this.item, {this.occurrence = 1, this.recycled = false});
  @override
  String get key => '${item.id}#$occurrence';
}

class MarkerEntry extends FeedEntry {
  final MarkerKind kind;
  final String label;
  final DateTime at;
  final int seq;
  const MarkerEntry(this.kind, this.label, this.at, this.seq);
  @override
  String get key => 'marker-$seq';
}

class FlatFeedSnapshot {
  final List<FeedEntry> entries;
  final int revision;
  final NetworkState network;
  final int poolSize;
  final int eligibleInPool;
  const FlatFeedSnapshot(this.entries, this.revision, this.network, this.poolSize, this.eligibleInPool);
}

class RefillRequest {
  final String reason;
  final int eligible;
  const RefillRequest(this.reason, this.eligible);
}

class MixerConfig {
  final int lookahead;
  final int lowWater;
  final int maxPool;
  final double sameSourceBackToBack;
  final double sameSourceRecent;
  final double sameFormatBackToBack;
  final double seenPenalty;
  final int recycleGap;
  final Duration refillCooldown;
  final String divingLabel;
  final String surfacingLabel;
  final String endOfPoolLabel;
  const MixerConfig({
    this.lookahead = 8,
    this.lowWater = 15,
    this.maxPool = 600,
    this.sameSourceBackToBack = 0.30,
    this.sameSourceRecent = 0.65,
    this.sameFormatBackToBack = 0.80,
    this.seenPenalty = 0.12,
    this.recycleGap = 12,
    this.refillCooldown = const Duration(seconds: 5),
    this.divingLabel = 'Buceando...',
    this.surfacingLabel = 'Volviendo a la superficie',
    this.endOfPoolLabel = 'No queda más contenido sin conexión',
  });
}

/// Motor que unifica TODAS las fuentes en un Feed Plano continuo, sin categorías.
///
/// Invariantes (lo que garantiza "sin reiniciar el scroll"):
///  · La lista comprometida es SOLO-AÑADIR: nunca se reordena ni se borra lo ya entregado.
///  · Los cambios de red solo añaden un marcador en la cola; las posiciones previas no se tocan.
///  · `updateItem` sustituye datos en su sitio (misma posición, misma `key`).
class FlatStreamMixer {
  final PreferenceModel prefs;
  final Clock clock;
  final Random random;
  final MixerConfig config;
  final EngineLogger log;

  final List<FeedEntry> _entries = [];
  final Map<String, AbyssalItem> _pool = {}; // LinkedHashMap: conserva el orden de llegada
  final Set<String> _known = {};
  final Set<String> _seen = {};
  final Map<String, int> _occurrences = {};
  final Map<String, double> _sourceWeights = {};
  NetworkState _network;
  int _cursor = -1;
  int _revision = 0;
  int _markerSeq = 0;
  DateTime? _lastRefill;
  final _snapCtrl = StreamController<FlatFeedSnapshot>.broadcast();
  final _refillCtrl = StreamController<RefillRequest>.broadcast();

  FlatStreamMixer({
    PreferenceModel? prefs,
    this.clock = const SystemClock(),
    Random? random,
    this.config = const MixerConfig(),
    this.log = const NullLogger(),
    NetworkState network = NetworkState.wifi,
  })  : prefs = prefs ?? PreferenceModel(),
        random = random ?? Random(),
        _network = network {
    if (!network.isOnline) _addMarker(MarkerKind.diving, config.divingLabel);
  }

  Stream<FlatFeedSnapshot> get snapshots => _snapCtrl.stream;
  Stream<RefillRequest> get refillRequests => _refillCtrl.stream;
  NetworkState get network => _network;
  int get cursor => _cursor;
  int get poolSize => _pool.length;

  FlatFeedSnapshot get snapshot => FlatFeedSnapshot(List.unmodifiable(_entries), _revision, _network, _pool.length, _eligibleCount());

  bool isAvailable(AbyssalItem it) => _network.isOnline || it.isOfflineCapable;

  bool _eligible(AbyssalItem it) => _network.isOnline || it.isOfflineCapable;
  int _eligibleCount() => _pool.values.where(_eligible).length;

  void _emit() {
    _revision++;
    if (!_snapCtrl.isClosed && _snapCtrl.hasListener) _snapCtrl.add(snapshot);
  }

  void _addMarker(MarkerKind k, String label) {
    _entries.add(MarkerEntry(k, label, clock.now(), _markerSeq++));
  }

  // ───────────────────────── entrada de contenido ─────────────────────────
  void setSourceWeight(String sourceId, double w) => _sourceWeights[sourceId] = w.clamp(0.0, 5.0).toDouble();

  /// Añade items de una fuente al "pozo" de candidatos (no al feed todavía).
  int ingest(String sourceId, Iterable<AbyssalItem> items) {
    var added = 0;
    for (final it in items) {
      if (_known.contains(it.id)) continue;
      _known.add(it.id);
      _pool[it.id] = it.copyWith(affinity: prefs.affinityOf(it));
      added++;
    }
    while (_pool.length > config.maxPool) {
      _pool.remove(_pool.keys.first);
    }
    log.log(LogLevel.info, 'MIXER', 'ingest $sourceId: +$added (pozo ${_pool.length})');
    ensureAhead();
    return added;
  }

  void removeSource(String sourceId) {
    _pool.removeWhere((_, it) => it.sourceId == sourceId);
    _emit();
  }

  /// Sustituye los datos de un item allí donde esté (pozo y feed) sin mover posiciones.
  void updateItem(AbyssalItem item) {
    final cur = _pool[item.id];
    if (cur != null) _pool[item.id] = item.copyWith(affinity: cur.affinity);
    var changed = cur != null;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e is ItemEntry && e.item.id == item.id) {
        _entries[i] = ItemEntry(item.copyWith(affinity: e.item.affinity), occurrence: e.occurrence, recycled: e.recycled);
        changed = true;
      }
    }
    if (changed) _emit();
  }

  // ───────────────────────── selección ─────────────────────────
  Iterable<ItemEntry> _recentItems(int n) {
    final out = <ItemEntry>[];
    for (var i = _entries.length - 1; i >= 0 && out.length < n; i--) {
      final e = _entries[i];
      if (e is ItemEntry) out.add(e);
    }
    return out; // del más reciente al más antiguo
  }

  double _weight(AbyssalItem it, List<ItemEntry> recent) {
    var w = (_sourceWeights[it.sourceId] ?? 1.0).clamp(0.05, 5.0).toDouble();
    w *= 0.5 + it.affinity * 1.5; // 0.5 .. 2.0
    final pub = it.publishedAt;
    if (pub != null) {
      final hours = max(0, clock.now().difference(pub).inMinutes) / 60.0;
      w *= 1 / pow(1 + hours / 72, 0.3);
    }
    if (_seen.contains(it.id)) w *= config.seenPenalty;
    if (recent.isNotEmpty) {
      final last = recent.first.item;
      if (last.sourceId == it.sourceId) {
        w *= config.sameSourceBackToBack;
      } else if (recent.any((r) => r.item.sourceId == it.sourceId)) {
        w *= config.sameSourceRecent;
      }
      if (last.format == it.format) w *= config.sameFormatBackToBack;
    }
    return max(w, 0.0001);
  }

  T _pickWeighted<T>(List<T> list, double Function(T) weight) {
    final ws = list.map(weight).toList();
    final total = ws.fold<double>(0, (a, b) => a + b);
    var r = random.nextDouble() * total;
    for (var i = 0; i < list.length; i++) {
      r -= ws[i];
      if (r <= 0) return list[i];
    }
    return list.last;
  }

  FeedEntry? _pickNext() {
    final recent = _recentItems(3).toList();
    final candidates = _pool.values.where(_eligible).toList();
    if (candidates.isNotEmpty) {
      final it = _pickWeighted<AbyssalItem>(candidates, (c) => _weight(c, recent));
      _pool.remove(it.id);
      _occurrences[it.id] = 1;
      return ItemEntry(it);
    }
    if (!_network.isOnline) {
      // Reciclado offline: reutiliza items ya vistos que tengan copia local, alejados del final.
      final firstRecent = max(0, _entries.length - config.recycleGap);
      final lastIndex = <String, int>{};
      final latest = <String, ItemEntry>{};
      for (var i = 0; i < _entries.length; i++) {
        final e = _entries[i];
        if (e is ItemEntry && e.item.isOfflineCapable) {
          lastIndex[e.item.id] = i;
          latest[e.item.id] = e;
        }
      }
      final pool = latest.values.where((e) => lastIndex[e.item.id]! < firstRecent).toList();
      if (pool.isNotEmpty) {
        final e = _pickWeighted<ItemEntry>(pool, (c) => _weight(c.item, recent));
        final n = (_occurrences[e.item.id] ?? 1) + 1;
        _occurrences[e.item.id] = n;
        return ItemEntry(e.item, occurrence: n, recycled: true);
      }
      final last = _entries.isEmpty ? null : _entries.last;
      if (last is MarkerEntry && last.kind == MarkerKind.endOfPool) return null;
      return MarkerEntry(MarkerKind.endOfPool, config.endOfPoolLabel, clock.now(), _markerSeq++);
    }
    return null;
  }

  /// Compromete hasta `count` entradas más AL FINAL del feed. Devuelve cuántas añadió.
  int extend(int count) {
    var added = 0;
    for (var i = 0; i < count; i++) {
      final e = _pickNext();
      if (e == null) break;
      _entries.add(e);
      added++;
      if (e is MarkerEntry && e.kind == MarkerKind.endOfPool) break;
    }
    if (added > 0) _emit();
    _checkRefill();
    return added;
  }

  /// Garantiza `lookahead` entradas por delante del cursor del lector.
  void ensureAhead() {
    final target = _cursor + 1 + config.lookahead;
    if (_entries.length < target) {
      extend(target - _entries.length);
    } else {
      _checkRefill();
    }
  }

  void _checkRefill() {
    if (!_network.isOnline) return;
    final eligible = _eligibleCount();
    if (eligible >= config.lowWater) return;
    final now = clock.now();
    if (_lastRefill != null && now.difference(_lastRefill!) < config.refillCooldown) return;
    _lastRefill = now;
    if (!_refillCtrl.isClosed && _refillCtrl.hasListener) _refillCtrl.add(RefillRequest(eligible == 0 ? 'empty' : 'lowWater', eligible));
  }

  // ───────────────────────── lector / interacción ─────────────────────────
  /// El lector informa de la posición visible; el mezclador extiende por delante.
  void updateCursor(int index) {
    if (index < 0) return;
    _cursor = index;
    if (index < _entries.length) {
      final e = _entries[index];
      if (e is ItemEntry) _seen.add(e.item.id);
    }
    ensureAhead();
  }

  void recordInteraction(AbyssalItem item, Interaction type, {Duration? dwell}) {
    prefs.apply(type, item, dwell: dwell);
    for (final id in _pool.keys.toList()) {
      final it = _pool[id]!;
      _pool[id] = it.copyWith(affinity: prefs.affinityOf(it));
    }
    log.log(LogLevel.debug, 'MIXER', '${type.name} ${item.format.name} → afinidad ${prefs.affinityOf(item).toStringAsFixed(2)}');
  }

  // ───────────────────────── red: Online ⇄ Offline ─────────────────────────
  /// Transición fluida: solo añade un marcador al final. Todo lo ya entregado (y el scroll) queda intacto.
  void setNetwork(NetworkState s) {
    if (s == _network) return;
    final wasOnline = _network.isOnline;
    _network = s;
    if (wasOnline && !s.isOnline) {
      _addMarker(MarkerKind.diving, config.divingLabel);
      log.log(LogLevel.info, 'MIXER', 'Online → Offline: marcador "${config.divingLabel}" en la posición ${_entries.length - 1}');
      _emit();
      ensureAhead();
    } else if (!wasOnline && s.isOnline) {
      _addMarker(MarkerKind.surfacing, config.surfacingLabel);
      log.log(LogLevel.info, 'MIXER', 'Offline → Online: marcador de superficie');
      _emit();
      ensureAhead();
    } else {
      _emit();
    }
  }

  // ───────────────────────── persistencia ─────────────────────────
  Map<String, dynamic> toJson() => {
        'prefs': prefs.toJson(),
        'weights': _sourceWeights,
        'seen': _seen.toList().reversed.take(2000).toList(),
      };

  void restore(Map<String, dynamic> j) {
    if (j['prefs'] is Map) {
      final p = PreferenceModel.fromJson(Map<String, dynamic>.from(j['prefs'] as Map));
      prefs.sourceBias
        ..clear()
        ..addAll(p.sourceBias);
      prefs.formatBias
        ..clear()
        ..addAll(p.formatBias);
      prefs.tagBias
        ..clear()
        ..addAll(p.tagBias);
      prefs.authorBias
        ..clear()
        ..addAll(p.authorBias);
    }
    for (final e in ((j['weights'] as Map?) ?? const {}).entries) {
      _sourceWeights[e.key.toString()] = (e.value as num).toDouble();
    }
    _seen.addAll(((j['seen'] as List?) ?? const []).map((e) => e.toString()));
  }

  Future<void> dispose() async {
    await _snapCtrl.close();
    await _refillCtrl.close();
  }
}
