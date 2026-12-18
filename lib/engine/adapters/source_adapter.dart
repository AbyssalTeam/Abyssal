import 'dart:async';

import 'package:abyssal/engine/core/clock.dart';
import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/core/hash.dart';
import 'package:abyssal/engine/core/http_gateway.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';

/// Contadores de una consulta (los rellena `AdapterContext.get`; luego se vuelcan a telemetría).
class FetchTrace {
  int requests = 0;
  int bytes = 0;
  int? lastStatus;
  int parseErrors = 0;
  final List<String> notes = [];
}

/// Entorno que recibe cada adaptador. Una instancia por consulta.
class AdapterContext {
  final HttpGateway http;
  final EngineLogger log;
  final Clock clock;
  final Duration timeout;
  final FetchTrace trace = FetchTrace();

  AdapterContext({
    required this.http,
    this.log = const NullLogger(),
    this.clock = const SystemClock(),
    this.timeout = const Duration(seconds: 12),
  });

  /// GET con trazado. Devuelve null si falla la conexión (no lanza).
  Future<HttpResponse?> get(Uri url, {String tag = 'NET', Map<String, String>? headers, int maxBytes = 8 * 1024 * 1024}) async {
    trace.requests++;
    try {
      final r = await http.get(url, headers: headers, timeout: timeout, maxBytes: maxBytes);
      trace.bytes += r.bodyBytes.length;
      trace.lastStatus = r.status;
      log.log(r.ok ? LogLevel.info : LogLevel.warn, tag, 'GET $url → ${r.status} ${r.bodyBytes.length}B');
      return r;
    } on HttpFailure catch (e) {
      trace.lastStatus = null;
      trace.notes.add(e.message);
      log.log(LogLevel.warn, tag, 'GET $url ✗ ${e.message}');
      return null;
    }
  }

  void parseError(String message) {
    trace.parseErrors++;
    trace.notes.add(message);
    log.log(LogLevel.warn, 'PARSE', message);
  }

  void note(String message) {
    trace.notes.add(message);
    log.log(LogLevel.info, 'ADAPTER', message);
  }
}

class AdapterResult {
  final List<AbyssalItem> items;

  /// Título de la fuente (si el adaptador lo conoce): el registro lo usa para nombrar la fuente.
  final String? title;
  const AdapterResult(this.items, {this.title});
  static const AdapterResult empty = AdapterResult(<AbyssalItem>[]);
}

/// Conector de fuente. Implementa un tipo de origen (RSS, Atom/YouTube, JSON, HTML…).
/// REGLA: un adaptador solo convierte "URL → List<AbyssalItem>"; nunca toca UI ni almacenamiento.
abstract class SourceAdapter {
  const SourceAdapter();

  String get id;
  String get displayName;

  /// Confianza (0..1) de que este adaptador sirve para la URL. Barata y síncrona (mira solo la URL).
  double match(Uri url);

  /// Crea el descriptor de la fuente, resolviendo lo necesario (feed autodescubierto, id de canal…).
  /// Devuelve null si no puede configurarse.
  Future<SourceDescriptor?> configure(Uri url, String sourceId, AdapterContext ctx) async => SourceDescriptor(
        id: sourceId,
        adapterId: id,
        url: url.toString(),
        endpoint: url.toString(),
        name: url.host,
      );

  Future<AdapterResult> fetch(SourceDescriptor source, AdapterContext ctx);
}

class DetectionAttempt {
  final String adapterId;
  final double score;
  final String outcome;
  final int items;
  const DetectionAttempt(this.adapterId, this.score, this.outcome, [this.items = 0]);
  @override
  String toString() => '$adapterId (${score.toStringAsFixed(2)}): $outcome${items > 0 ? ' · $items items' : ''}';
}

class DetectionResult {
  final SourceDescriptor? descriptor;
  final AdapterResult? result;
  final List<DetectionAttempt> attempts;
  const DetectionResult(this.descriptor, this.result, this.attempts);
  bool get found => descriptor != null && result != null && result!.items.isNotEmpty;
}

/// Registro dinámico de conectores: se pueden añadir/quitar en tiempo de ejecución.
class AdapterRegistry {
  final HttpGateway http;
  final EngineLogger log;
  final Clock clock;
  final ConnectorLogSink sink;
  final Duration timeout;
  final Map<String, SourceAdapter> _adapters = {};

  AdapterRegistry({
    required this.http,
    this.log = const NullLogger(),
    this.clock = const SystemClock(),
    this.sink = const NullSink(),
    this.timeout = const Duration(seconds: 12),
  });

  List<SourceAdapter> get adapters => List.unmodifiable(_adapters.values);
  SourceAdapter? operator [](String id) => _adapters[id];

  void register(SourceAdapter adapter) {
    _adapters[adapter.id] = adapter;
    log.log(LogLevel.info, 'REGISTRY', 'conector registrado: ${adapter.id}');
  }

  bool unregister(String id) {
    final removed = _adapters.remove(id) != null;
    if (removed) log.log(LogLevel.info, 'REGISTRY', 'conector retirado: $id');
    return removed;
  }

  AdapterContext _ctx() => AdapterContext(http: http, log: log, clock: clock, timeout: timeout);

  /// Normaliza lo que escribe el usuario ("r/gifs", "pinterest", "foo.com/x") a una URL http(s).
  static Uri? normalize(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    final sub = RegExp(r'^/?r/([A-Za-z0-9_+]+)/?$').firstMatch(s);
    if (sub != null) s = 'https://www.reddit.com/r/${sub.group(1)}/';
    final bsky = RegExp(r'^@?([a-z0-9-]+(?:\.[a-z0-9-]+)*\.bsky\.social)$', caseSensitive: false).firstMatch(s);
    if (bsky != null) s = 'https://bsky.app/profile/${bsky.group(1)}';
    if (RegExp(r'^[a-z0-9-]{2,}$', caseSensitive: false).hasMatch(s)) s = '$s.com';
    if (!s.startsWith('http://') && !s.startsWith('https://')) s = 'https://$s';
    final u = Uri.tryParse(s);
    if (u == null || u.host.isEmpty || !u.host.contains('.')) return null;
    return u;
  }

  /// Autodetección: prueba los adaptadores por orden de confianza y se queda con el primero que
  /// devuelva items reales.
  Future<DetectionResult> detect(String raw, {int maxCandidates = 4}) async {
    final attempts = <DetectionAttempt>[];
    final uri = normalize(raw);
    if (uri == null) {
      attempts.add(const DetectionAttempt('-', 0, 'URL inválida'));
      return DetectionResult(null, null, attempts);
    }
    final sourceId = 's_${stableId(uri.toString()).substring(0, 10)}';
    final ranked = <MapEntry<SourceAdapter, double>>[];
    for (final a in _adapters.values) {
      final s = a.match(uri);
      if (s > 0) ranked.add(MapEntry(a, s));
    }
    ranked.sort((x, y) => y.value.compareTo(x.value));
    log.log(LogLevel.info, 'DETECT', '${uri.toString()} → candidatos: ${ranked.map((e) => '${e.key.id}:${e.value.toStringAsFixed(2)}').join(', ')}');

    for (final e in ranked.take(maxCandidates)) {
      final adapter = e.key;
      try {
        final cfgCtx = _ctx();
        final desc = await adapter.configure(uri, sourceId, cfgCtx);
        if (desc == null) {
          attempts.add(DetectionAttempt(adapter.id, e.value, 'configure → null'));
          continue;
        }
        final res = await fetch(desc);
        if (res.items.isEmpty) {
          attempts.add(DetectionAttempt(adapter.id, e.value, 'sin items'));
          continue;
        }
        final named = (res.title != null && res.title!.trim().isNotEmpty) ? desc.copyWith(name: res.title!.trim()) : desc;
        attempts.add(DetectionAttempt(adapter.id, e.value, 'OK', res.items.length));
        return DetectionResult(named, res, attempts);
      } catch (err) {
        attempts.add(DetectionAttempt(adapter.id, e.value, 'error: $err'));
        log.log(LogLevel.error, 'DETECT', '${adapter.id}: $err');
      }
    }
    return DetectionResult(null, null, attempts);
  }

  /// Consulta una fuente. Nunca lanza: los errores se registran y se devuelve un resultado vacío.
  Future<AdapterResult> fetch(SourceDescriptor source) async {
    final adapter = _adapters[source.adapterId];
    final now = clock.now();
    if (adapter == null) {
      sink.report(ConnectorReport(
          connectorId: source.adapterId, sourceId: source.id, url: source.endpoint, at: now, error: 'conector no registrado'));
      log.log(LogLevel.error, 'REGISTRY', 'conector no registrado: ${source.adapterId}');
      return AdapterResult.empty;
    }
    final ctx = _ctx();
    final sw = Stopwatch()..start();
    var res = AdapterResult.empty;
    String? err;
    try {
      res = await adapter.fetch(source, ctx);
    } catch (e, st) {
      err = '$e';
      log.log(LogLevel.error, adapter.id, 'excepción en fetch: $e\n$st');
    }
    sw.stop();
    err ??= res.items.isEmpty ? (ctx.trace.notes.isNotEmpty ? ctx.trace.notes.last : 'sin items') : null;
    sink.report(ConnectorReport(
      connectorId: adapter.id,
      sourceId: source.id,
      url: source.endpoint,
      at: now,
      httpStatus: ctx.trace.lastStatus,
      bytes: ctx.trace.bytes,
      requests: ctx.trace.requests,
      items: res.items.length,
      parseErrors: ctx.trace.parseErrors,
      millis: sw.elapsedMilliseconds,
      error: err,
    ));
    log.log(LogLevel.info, adapter.id, '${source.name}: ${res.items.length} items en ${sw.elapsedMilliseconds}ms');
    return res;
  }
}
