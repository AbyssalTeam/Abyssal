import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:abyssal/engine/core/clock.dart';
import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/core/hash.dart';
import 'package:abyssal/engine/core/http_gateway.dart';
import 'package:abyssal/engine/core/network.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';

class VaultConfig {
  /// Caché AUTOMÁTICA (efímera, solo Wi-Fi, con límite de tamaño y expulsión LRU).
  final Directory cacheDir;

  /// Bóveda MANUAL (permanente, nunca se purga sola).
  final Directory vaultDir;
  final int wifiCacheLimitBytes;
  final int maxCacheAssetBytes;
  final int maxVaultAssetBytes;
  final int cachePagesPerChapter;
  final bool autoCacheOnWifi;

  const VaultConfig({
    required this.cacheDir,
    required this.vaultDir,
    this.wifiCacheLimitBytes = 200 * 1024 * 1024,
    this.maxCacheAssetBytes = 8 * 1024 * 1024,
    this.maxVaultAssetBytes = 150 * 1024 * 1024,
    this.cachePagesPerChapter = 3,
    this.autoCacheOnWifi = true,
  });
}

enum VaultStatus { complete, partial, failed }

class VaultProgress {
  final int done;
  final int total;
  final int bytes;
  final String url;
  const VaultProgress(this.done, this.total, this.bytes, this.url);
}

class VaultResult {
  final VaultStatus status;
  final AbyssalItem item;
  final int missing;
  final int bytes;
  final List<String> notes;
  const VaultResult(this.status, this.item, this.missing, this.bytes, this.notes);
}

class VaultStats {
  final int cacheBytes;
  final int cacheLimit;
  final int cacheAssets;
  final int vaultBytes;
  final int vaultItems;
  const VaultStats(this.cacheBytes, this.cacheLimit, this.cacheAssets, this.vaultBytes, this.vaultItems);
}

class ImportReport {
  final int added;
  final int skipped;
  final int rehydrated;
  final int failed;
  const ImportReport(this.added, this.skipped, this.rehydrated, this.failed);
}

class _CacheRec {
  final String url;
  final String rel;
  final int bytes;
  final String itemId;
  DateTime lastAccess;
  _CacheRec(this.url, this.rel, this.bytes, this.itemId, this.lastAccess);
  Map<String, dynamic> toJson() => {'url': url, 'rel': rel, 'bytes': bytes, 'item': itemId, 'at': lastAccess.toIso8601String()};
  factory _CacheRec.fromJson(Map<String, dynamic> j) => _CacheRec((j['url'] ?? '').toString(), (j['rel'] ?? '').toString(), (j['bytes'] as num?)?.toInt() ?? 0,
      (j['item'] ?? '').toString(), DateTime.tryParse((j['at'] ?? '').toString()) ?? DateTime.fromMillisecondsSinceEpoch(0));
}

class _VaultRec {
  AbyssalItem item; // sin rutas locales (se aplican en `decorate`)
  final Map<String, String> assets; // url → ruta relativa dentro de vaultDir
  int bytes;
  final DateTime savedAt;
  int missing;
  bool needsRehydrate;
  _VaultRec(this.item, this.assets, this.bytes, this.savedAt, {this.missing = 0, this.needsRehydrate = false});
  Map<String, dynamic> toJson() => {
        'item': item.toJson(),
        'assets': assets,
        'bytes': bytes,
        'saved': savedAt.toIso8601String(),
        'missing': missing,
        'rehydrate': needsRehydrate,
      };
  factory _VaultRec.fromJson(Map<String, dynamic> j) => _VaultRec(
        AbyssalItem.fromJson(Map<String, dynamic>.from(j['item'] as Map)),
        {for (final e in ((j['assets'] as Map?) ?? const {}).entries) e.key.toString(): e.value.toString()},
        (j['bytes'] as num?)?.toInt() ?? 0,
        DateTime.tryParse((j['saved'] ?? '').toString()) ?? DateTime.fromMillisecondsSinceEpoch(0),
        missing: (j['missing'] as num?)?.toInt() ?? 0,
        needsRehydrate: j['rehydrate'] == true,
      );
}

/// Doble sistema offline:
///  1) CACHÉ Wi-Fi automática: miniaturas y primeras páginas, solo con Wi-Fi, con tope de tamaño (LRU).
///  2) BÓVEDA manual: descarga COMPLETA (capítulos, imágenes, vídeo directo) que persiste siempre.
/// Más exportación/importación .json de la Bóveda.
class OfflineVaultManager {
  final HttpGateway http;
  final VaultConfig config;
  final Clock clock;
  final EngineLogger log;

  final Map<String, _CacheRec> _cache = {}; // clave: hash(url)
  final Map<String, _VaultRec> _vault = {}; // clave: itemId
  final Map<String, String> _vaultByUrl = {}; // url → ruta absoluta
  Future<void> _tail = Future<void>.value();
  bool _ready = false;

  OfflineVaultManager({required this.http, required this.config, this.clock = const SystemClock(), this.log = const NullLogger()});

  File get _cacheIndex => File('${config.cacheDir.path}/cache_index.json');
  File get _vaultIndex => File('${config.vaultDir.path}/vault_index.json');

  Future<T> _sync<T>(Future<T> Function() f) {
    final c = Completer<T>();
    final prev = _tail;
    _tail = c.future.then<void>((_) {}, onError: (_) {});
    prev.then((_) async {
      try {
        c.complete(await f());
      } catch (e, st) {
        c.completeError(e, st);
      }
    });
    return c.future;
  }

  // ───────────────────────── arranque ─────────────────────────
  Future<void> init() => _sync(() async {
        await config.cacheDir.create(recursive: true);
        await config.vaultDir.create(recursive: true);
        _cache.clear();
        _vault.clear();
        if (await _cacheIndex.exists()) {
          try {
            for (final e in jsonDecode(await _cacheIndex.readAsString()) as List) {
              final r = _CacheRec.fromJson(Map<String, dynamic>.from(e as Map));
              if (await File('${config.cacheDir.path}/${r.rel}').exists()) _cache[stableId(r.url)] = r;
            }
          } catch (e) {
            log.log(LogLevel.error, 'VAULT', 'índice de caché ilegible: $e');
          }
        }
        if (await _vaultIndex.exists()) {
          try {
            for (final e in jsonDecode(await _vaultIndex.readAsString()) as List) {
              final r = _VaultRec.fromJson(Map<String, dynamic>.from(e as Map));
              _vault[r.item.id] = r;
            }
          } catch (e) {
            log.log(LogLevel.error, 'VAULT', 'índice de bóveda ilegible: $e');
          }
        }
        _reindex();
        _ready = true;
        log.log(LogLevel.info, 'VAULT', 'init: caché ${_cache.length} recursos, bóveda ${_vault.length} items');
      });

  void _reindex() {
    _vaultByUrl.clear();
    for (final r in _vault.values) {
      if (r.needsRehydrate) continue;
      r.assets.forEach((url, rel) => _vaultByUrl[url] = '${config.vaultDir.path}/$rel');
    }
  }

  Future<void> _atomicWrite(File f, String content) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(content);
    await tmp.rename(f.path);
  }

  Future<void> _saveCacheIndex() => _atomicWrite(_cacheIndex, jsonEncode(_cache.values.map((r) => r.toJson()).toList()));
  Future<void> _saveVaultIndex() => _atomicWrite(_vaultIndex, jsonEncode(_vault.values.map((r) => r.toJson()).toList()));

  static String _ext(String url) {
    final path = Uri.tryParse(url)?.path ?? url;
    final m = RegExp(r'\.(jpe?g|png|gif|webp|avif|bmp|mp4|webm|m4v|mov)$', caseSensitive: false).firstMatch(path);
    return m == null ? '.bin' : '.${m.group(1)!.toLowerCase()}';
  }

  // ───────────────────────── consulta ─────────────────────────
  OfflineState stateOf(String itemId) {
    final v = _vault[itemId];
    if (v != null && !v.needsRehydrate) return OfflineState.vaulted;
    if (_cache.values.any((r) => r.itemId == itemId)) return OfflineState.wifiCached;
    return OfflineState.onlineOnly;
  }

  String? localPathFor(String url) {
    final v = _vaultByUrl[url];
    if (v != null && File(v).existsSync()) return v;
    final c = _cache[stableId(url)];
    if (c != null) {
      final p = '${config.cacheDir.path}/${c.rel}';
      if (File(p).existsSync()) {
        c.lastAccess = clock.now();
        return p;
      }
    }
    return null;
  }

  MediaRef _withLocal(MediaRef m) {
    final p = localPathFor(m.url);
    return p == null ? m.copyWith(clearLocal: true) : m.copyWith(localPath: p);
  }

  /// Devuelve el item con su estado offline real y las rutas locales de cada recurso.
  AbyssalItem decorate(AbyssalItem it) {
    final st = stateOf(it.id);
    return it.copyWith(
      offline: st,
      thumbnail: it.thumbnail == null ? null : _withLocal(it.thumbnail!),
      video: it.video == null ? null : _withLocal(it.video!),
      pages: it.pages.isEmpty ? null : it.pages.map(_withLocal).toList(),
    );
  }

  bool isVaulted(String itemId) => stateOf(itemId) == OfflineState.vaulted;

  VaultStats stats() => VaultStats(
        _cache.values.fold<int>(0, (a, r) => a + r.bytes),
        config.wifiCacheLimitBytes,
        _cache.length,
        _vault.values.fold<int>(0, (a, r) => a + r.bytes),
        _vault.values.where((r) => !r.needsRehydrate).length,
      );

  List<AbyssalItem> vaultedItems() => [for (final r in _vault.values) if (!r.needsRehydrate) decorate(r.item)];

  // ───────────────────────── caché Wi-Fi ─────────────────────────
  List<MediaRef> _cacheTargets(AbyssalItem it) => [
        if (it.thumbnail != null) it.thumbnail!,
        ...it.pages.take(config.cachePagesPerChapter),
      ];

  /// Cachea miniatura + primeras páginas. Solo con Wi-Fi y si la caché automática está activa.
  /// Devuelve true si el item queda en estado wifiCached.
  Future<bool> cacheItem(AbyssalItem item, NetworkState net) => _sync(() async {
        if (!config.autoCacheOnWifi || net != NetworkState.wifi) return false;
        if (_vault[item.id] != null && !_vault[item.id]!.needsRehydrate) return false;
        var ok = false;
        final seen = <String>{};
        for (final m in _cacheTargets(item)) {
          if (m.kind != MediaKind.image || !m.url.startsWith('http') || !seen.add(m.url)) continue;
          final key = stableId(m.url);
          final existing = _cache[key];
          if (existing != null && File('${config.cacheDir.path}/${existing.rel}').existsSync()) {
            existing.lastAccess = clock.now();
            ok = true;
            continue;
          }
          final rel = '$key${_ext(m.url)}';
          try {
            final n = await http.download(Uri.parse(m.url), File('${config.cacheDir.path}/$rel'), maxBytes: config.maxCacheAssetBytes, timeout: const Duration(seconds: 20));
            _cache[key] = _CacheRec(m.url, rel, n, item.id, clock.now());
            ok = true;
          } on HttpFailure catch (e) {
            log.log(LogLevel.warn, 'CACHE', '${m.url} ✗ ${e.message}');
          }
        }
        await _evict();
        await _saveCacheIndex();
        return ok;
      });

  Future<int> cacheBatch(Iterable<AbyssalItem> items, NetworkState net, {int max = 20}) async {
    var n = 0;
    for (final it in items.take(max)) {
      if (await cacheItem(it, net)) n++;
    }
    log.log(LogLevel.info, 'CACHE', 'lote: $n/${items.length.clamp(0, max)} items cacheados (${net.name})');
    return n;
  }

  Future<void> _evict() async {
    var total = _cache.values.fold<int>(0, (a, r) => a + r.bytes);
    if (total <= config.wifiCacheLimitBytes) return;
    final byAge = _cache.entries.toList()..sort((a, b) => a.value.lastAccess.compareTo(b.value.lastAccess));
    for (final e in byAge) {
      if (total <= config.wifiCacheLimitBytes) break;
      try {
        final f = File('${config.cacheDir.path}/${e.value.rel}');
        if (await f.exists()) await f.delete();
      } catch (_) {}
      total -= e.value.bytes;
      _cache.remove(e.key);
      log.log(LogLevel.debug, 'CACHE', 'expulsado ${e.value.url} (LRU)');
    }
  }

  Future<void> clearCache() => _sync(() async {
        for (final r in _cache.values) {
          try {
            final f = File('${config.cacheDir.path}/${r.rel}');
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
        _cache.clear();
        await _saveCacheIndex();
        log.log(LogLevel.info, 'CACHE', 'caché vaciada');
      });

  // ───────────────────────── Bóveda ─────────────────────────
  /// Descarga completa. Obligatorios: miniatura y todas las páginas. Opcional: vídeo directo (mp4/webm).
  Future<VaultResult> vaultItem(AbyssalItem item, {void Function(VaultProgress)? onProgress}) => _sync(() async {
        final existing = _vault[item.id];
        if (existing != null && !existing.needsRehydrate && existing.missing == 0) {
          return VaultResult(VaultStatus.complete, decorate(item), 0, existing.bytes, const ['ya estaba en la bóveda']);
        }
        final required = <MediaRef>[
          if (item.thumbnail != null) item.thumbnail!,
          ...item.pages,
        ];
        final optional = <MediaRef>[
          if (item.video != null && item.video!.kind == MediaKind.video) item.video!,
        ];
        final seen = <String>{};
        final all = <(MediaRef, bool)>[
          for (final m in required)
            if (m.url.startsWith('http') && seen.add(m.url)) (m, true),
          for (final m in optional)
            if (m.url.startsWith('http') && seen.add(m.url)) (m, false),
        ];
        final notes = <String>[];
        if (item.video != null && item.video!.kind != MediaKind.video) {
          notes.add('vídeo ${item.video!.kind.name} no descargable (se reproducirá online)');
        }
        final dir = Directory('${config.vaultDir.path}/${item.id}');
        await dir.create(recursive: true);
        final assets = <String, String>{...?existing?.assets};
        var bytes = existing?.bytes ?? 0;
        var missingRequired = 0;
        var downloaded = 0;
        var i = 0;
        for (final (m, req) in all) {
          i++;
          if (assets.containsKey(m.url) && File('${config.vaultDir.path}/${assets[m.url]}').existsSync()) {
            onProgress?.call(VaultProgress(i, all.length, bytes, m.url));
            continue;
          }
          final rel = '${item.id}/${i.toString().padLeft(3, '0')}-${stableId(m.url).substring(0, 8)}${_ext(m.url)}';
          final dest = File('${config.vaultDir.path}/$rel');
          try {
            final cached = _cache[stableId(m.url)];
            int n;
            if (cached != null && File('${config.cacheDir.path}/${cached.rel}').existsSync()) {
              await File('${config.cacheDir.path}/${cached.rel}').copy(dest.path);
              n = cached.bytes;
            } else {
              n = await http.download(Uri.parse(m.url), dest,
                  maxBytes: req ? config.maxCacheAssetBytes * 4 : config.maxVaultAssetBytes, timeout: Duration(seconds: req ? 30 : 180));
            }
            assets[m.url] = rel;
            bytes += n;
            downloaded++;
          } on HttpFailure catch (e) {
            notes.add('${m.url} ✗ ${e.message}');
            if (req) missingRequired++;
            log.log(LogLevel.warn, 'VAULT', '${m.url} ✗ ${e.message}');
          }
          onProgress?.call(VaultProgress(i, all.length, bytes, m.url));
        }
        if (assets.isEmpty || (downloaded == 0 && existing == null)) {
          try {
            if (await dir.exists() && dir.listSync().isEmpty) await dir.delete();
          } catch (_) {}
          return VaultResult(VaultStatus.failed, item, all.length, 0, notes);
        }
        final clean = _stripLocal(item);
        _vault[item.id] = _VaultRec(clean, assets, bytes, clock.now(), missing: missingRequired);
        // lo ya bóveda no necesita copia en caché
        for (final url in assets.keys) {
          final c = _cache.remove(stableId(url));
          if (c != null) {
            try {
              await File('${config.cacheDir.path}/${c.rel}').delete();
            } catch (_) {}
          }
        }
        _reindex();
        await _saveVaultIndex();
        await _saveCacheIndex();
        final status = missingRequired == 0 ? VaultStatus.complete : VaultStatus.partial;
        log.log(LogLevel.info, 'VAULT', '${item.title}: ${status.name} · ${assets.length} recursos · $bytes B');
        return VaultResult(status, decorate(item), missingRequired, bytes, notes);
      });

  Future<void> unvault(String itemId) => _sync(() async {
        final r = _vault.remove(itemId);
        if (r == null) return;
        try {
          final d = Directory('${config.vaultDir.path}/$itemId');
          if (await d.exists()) await d.delete(recursive: true);
        } catch (e) {
          log.log(LogLevel.warn, 'VAULT', 'no se pudo borrar $itemId: $e');
        }
        _reindex();
        await _saveVaultIndex();
        log.log(LogLevel.info, 'VAULT', 'retirado $itemId');
      });

  AbyssalItem _stripLocal(AbyssalItem it) => it.copyWith(
        offline: OfflineState.onlineOnly,
        thumbnail: it.thumbnail?.copyWith(clearLocal: true),
        video: it.video?.copyWith(clearLocal: true),
        pages: it.pages.map((p) => p.copyWith(clearLocal: true)).toList(),
      );

  // ───────────────────────── exportar / importar .json ─────────────────────────
  /// Metadatos de la Bóveda (NO los binarios: se vuelven a descargar al importar con `rehydrate`).
  Map<String, dynamic> exportVault() => {
        'vault': [
          for (final r in _vault.values)
            {
              'item': _stripLocal(r.item).toJson(),
              'assets': r.assets.keys.toList(),
              'bytes': r.bytes,
              'saved': r.savedAt.toIso8601String(),
            }
        ],
      };

  String exportJson() => const JsonEncoder.withIndent('  ').convert({
        'format': 'abyssal-vault',
        'version': 1,
        'exportedAt': clock.now().toIso8601String(),
        ...exportVault(),
      });

  /// Fusiona sin duplicar ids. Con `rehydrate` (y Wi-Fi/datos) vuelve a descargar los recursos.
  Future<ImportReport> importVault(Map<String, dynamic> data, {bool rehydrate = false}) async {
    var added = 0;
    var skipped = 0;
    await _sync(() async {
      for (final e in ((data['vault'] as List?) ?? const [])) {
        try {
          final m = Map<String, dynamic>.from(e as Map);
          final item = AbyssalItem.fromJson(Map<String, dynamic>.from(m['item'] as Map));
          if (item.id.isEmpty || _vault.containsKey(item.id)) {
            skipped++;
            continue;
          }
          _vault[item.id] = _VaultRec(item, {}, 0, DateTime.tryParse((m['saved'] ?? '').toString()) ?? clock.now(), needsRehydrate: true);
          added++;
        } catch (err) {
          skipped++;
          log.log(LogLevel.warn, 'VAULT', 'entrada de importación ilegible: $err');
        }
      }
      await _saveVaultIndex();
    });
    var rehydrated = 0;
    var failed = 0;
    if (rehydrate) {
      final r = await rehydrateAll();
      rehydrated = r.$1;
      failed = r.$2;
    }
    log.log(LogLevel.info, 'VAULT', 'importado: +$added, omitidos $skipped, rehidratados $rehydrated');
    return ImportReport(added, skipped, rehydrated, failed);
  }

  Future<ImportReport> importJson(String json, {bool rehydrate = false}) async {
    final d = jsonDecode(json);
    if (d is! Map) throw const FormatException('El JSON no es un objeto');
    return importVault(Map<String, dynamic>.from(d), rehydrate: rehydrate);
  }

  /// Descarga los recursos de las entradas importadas. Devuelve (hechas, fallidas).
  Future<(int, int)> rehydrateAll({void Function(VaultProgress)? onProgress}) async {
    final pending = _vault.values.where((r) => r.needsRehydrate).map((r) => r.item).toList();
    var ok = 0;
    var bad = 0;
    for (final it in pending) {
      await _sync(() async {
        _vault.remove(it.id); // se recrea como entrada completa
      });
      final res = await vaultItem(it, onProgress: onProgress);
      if (res.status == VaultStatus.failed) {
        bad++;
        await _sync(() async {
          _vault[it.id] = _VaultRec(it, {}, 0, clock.now(), needsRehydrate: true);
          await _saveVaultIndex();
        });
      } else {
        ok++;
      }
    }
    return (ok, bad);
  }

  bool get isReady => _ready;
}
