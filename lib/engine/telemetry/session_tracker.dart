import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:abyssal/engine/core/clock.dart';
import 'package:abyssal/engine/core/diagnostics.dart';

/// Odómetro de exploración: cuánto has "buceado" en el feed.
enum OdometerZone { planet, orbit, space }

extension OdometerZoneX on OdometerZone {
  String get label {
    switch (this) {
      case OdometerZone.planet:
        return 'Planeta';
      case OdometerZone.orbit:
        return 'Órbita';
      case OdometerZone.space:
        return 'Espacio';
    }
  }
}

class OdometerReading {
  final OdometerZone zone;
  final int depth;

  /// Progreso dentro de la zona actual (0..1). En el Espacio siempre 1.
  final double progress;

  /// Items que faltan para la siguiente zona (null en el Espacio).
  final int? toNext;
  const OdometerReading(this.zone, this.depth, this.progress, this.toNext);
  String get label => zone.label;
}

class SessionConfig {
  /// Profundidad (items recorridos) donde termina cada zona.
  final int planetUntil;
  final int orbitUntil;
  final Duration restEvery;
  final Duration restSnooze;

  /// Sin actividad durante este tiempo, el reloj de uso activo se detiene.
  final Duration idleTimeout;

  /// Una pausa de este tamaño cuenta como descanso (reinicia el aviso).
  final Duration naturalBreak;
  final int maxRecordsPerConnector;
  const SessionConfig({
    this.planetUntil = 60,
    this.orbitUntil = 200,
    this.restEvery = const Duration(minutes: 40),
    this.restSnooze = const Duration(minutes: 10),
    this.idleTimeout = const Duration(minutes: 3),
    this.naturalBreak = const Duration(minutes: 5),
    this.maxRecordsPerConnector = 50,
  });
}

class RestReminder {
  final Duration activeFor;
  final int count;
  final String message;
  const RestReminder(this.activeFor, this.count, this.message);
}

class ConnectorStats {
  final String connectorId;
  int fetches = 0;
  int successes = 0;
  int failures = 0;
  int items = 0;
  int bytes = 0;
  int parseErrors = 0;
  int totalMillis = 0;
  ConnectorReport? last;
  String? lastError;
  String? activeError;
  ConnectorStats(this.connectorId);

  double get successRate => fetches == 0 ? 0 : successes / fetches;
  int get avgMillis => fetches == 0 ? 0 : totalMillis ~/ fetches;

  Map<String, dynamic> toJson() => {
        'connector': connectorId,
        'fetches': fetches,
        'ok': successes,
        'failed': failures,
        'successRate': double.parse(successRate.toStringAsFixed(3)),
        'items': items,
        'bytes': bytes,
        'parseErrors': parseErrors,
        'avgMs': avgMillis,
        if (lastError != null) 'lastError': lastError,
      };
}

/// Seguimiento LOCAL de la sesión (nada sale del dispositivo): profundidad, odómetro, avisos de
/// descanso y diagnóstico por conector. Implementa `ConnectorLogSink` para recibir los informes.
class SessionTracker implements ConnectorLogSink {
  final Clock clock;
  final SessionConfig config;
  final EngineLogger log;

  DateTime? _lastTick;
  DateTime? _lastActivity;
  bool _running = false;
  Duration _active = Duration.zero;
  Duration _sinceBreak = Duration.zero;
  int _depth = 0;
  int _viewed = 0;
  int _restCount = 0;
  OdometerZone? _lastZone;
  Timer? _ticker;

  int _lifetimeDepth = 0;
  int _lifetimeSeconds = 0;
  int _sessions = 0;

  final Map<String, ConnectorStats> _stats = {};
  final Map<String, List<ConnectorReport>> _records = {};

  final _odoCtrl = StreamController<OdometerReading>.broadcast();
  final _restCtrl = StreamController<RestReminder>.broadcast();

  SessionTracker({this.clock = const SystemClock(), this.config = const SessionConfig(), this.log = const NullLogger()});

  Stream<OdometerReading> get odometerChanges => _odoCtrl.stream;
  Stream<RestReminder> get restReminders => _restCtrl.stream;

  // ───────────────────────── sesión ─────────────────────────
  void start() {
    final now = clock.now();
    _lastTick = now;
    _lastActivity = now;
    _running = true;
    _sessions++;
    log.log(LogLevel.info, 'SESSION', 'sesión #$_sessions iniciada');
  }

  void pause() {
    _advance();
    _running = false;
  }

  void resume() {
    final now = clock.now();
    _lastTick = now;
    _lastActivity = now;
    _running = true;
  }

  /// Cuenta tiempo de uso activo hasta ahora (limitado por el tiempo de inactividad).
  void _advance() {
    final now = clock.now();
    final prev = _lastTick ?? now;
    _lastTick = now;
    if (!_running) return;
    final lastAct = _lastActivity ?? now;
    final idleStart = lastAct.add(config.idleTimeout);
    final end = now.isBefore(idleStart) ? now : idleStart;
    if (end.isAfter(prev)) {
      final dt = end.difference(prev);
      _active += dt;
      _sinceBreak += dt;
    }
    if (now.difference(lastAct) >= config.naturalBreak) _sinceBreak = Duration.zero;
  }

  void touch() {
    _advance();
    _lastActivity = clock.now();
  }

  Duration get activeTime {
    _advance();
    return _active;
  }

  Duration get sinceBreak {
    _advance();
    return _sinceBreak;
  }

  // ───────────────────────── profundidad y odómetro ─────────────────────────
  OdometerReading _reading(int depth) {
    if (depth < config.planetUntil) {
      return OdometerReading(OdometerZone.planet, depth, depth / config.planetUntil, config.planetUntil - depth);
    }
    if (depth < config.orbitUntil) {
      final span = config.orbitUntil - config.planetUntil;
      return OdometerReading(OdometerZone.orbit, depth, (depth - config.planetUntil) / span, config.orbitUntil - depth);
    }
    return OdometerReading(OdometerZone.space, depth, 1.0, null);
  }

  OdometerReading get odometer => _reading(_depth);
  int get depth => _depth;
  int get viewedCount => _viewed;

  /// Llamar cuando un item pasa a ser el visible (`index` = posición en el feed).
  void onItemViewed(int index) {
    touch();
    _viewed++;
    final d = max(_depth, index + 1);
    final changed = d != _depth;
    _depth = d;
    final r = _reading(_depth);
    if (changed && !_odoCtrl.isClosed && _odoCtrl.hasListener) _odoCtrl.add(r);
    if (_lastZone != r.zone) {
      if (_lastZone != null) log.log(LogLevel.info, 'ODOMETER', 'cambio de zona: ${_lastZone!.label} → ${r.label} (profundidad $_depth)');
      _lastZone = r.zone;
    }
    evaluateRest();
  }

  // ───────────────────────── descanso ─────────────────────────
  /// Devuelve un aviso si toca descansar (y lo emite). Se puede llamar a mano o con `startTicker`.
  RestReminder? evaluateRest() {
    _advance();
    if (_sinceBreak < config.restEvery) return null;
    _restCount++;
    final mins = _sinceBreak.inMinutes;
    final r = RestReminder(_sinceBreak, _restCount, 'Llevas $mins min buceando seguido. Es buen momento para una pausa.');
    _sinceBreak = Duration.zero;
    log.log(LogLevel.info, 'SESSION', 'aviso de descanso #$_restCount tras $mins min');
    if (!_restCtrl.isClosed && _restCtrl.hasListener) _restCtrl.add(r);
    return r;
  }

  /// "Recuérdamelo luego": vuelve a avisar en `restSnooze`.
  void snoozeRest() {
    _advance();
    _sinceBreak = config.restEvery - config.restSnooze;
  }

  void startTicker({Duration every = const Duration(seconds: 30)}) {
    _ticker?.cancel();
    _ticker = Timer.periodic(every, (_) => evaluateRest());
  }

  void stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  // ───────────────────────── diagnóstico por conector ─────────────────────────
  @override
  void report(ConnectorReport r) {
    final s = _stats.putIfAbsent(r.connectorId, () => ConnectorStats(r.connectorId));
    s.fetches++;
    s.totalMillis += r.millis;
    s.bytes += r.bytes;
    s.items += r.items;
    s.parseErrors += r.parseErrors;
    s.last = r;
    if (r.ok) {
      s.successes++;
      s.activeError = null;
    } else {
      s.failures++;
      final err = r.error ?? 'sin items';
      s.lastError = err;
      s.activeError = err;
    }
    final list = _records.putIfAbsent(r.connectorId, () => []);
    list.add(r);
    if (list.length > config.maxRecordsPerConnector) list.removeAt(0);
    log.log(r.ok ? LogLevel.info : LogLevel.warn, 'CONNECTOR',
        '${r.connectorId} [${r.sourceId}] ${r.items} items · HTTP ${r.httpStatus ?? '-'} · ${r.bytes}B · ${r.millis}ms${r.error != null ? ' · ${r.error}' : ''}');
  }

  Map<String, ConnectorStats> get connectorStats => Map.unmodifiable(_stats);
  List<ConnectorReport> recordsFor(String connectorId) => List.unmodifiable(_records[connectorId] ?? const []);

  /// Texto legible para la pantalla de diagnóstico / para pegar en un issue.
  String diagnosticsText() {
    final b = StringBuffer()
      ..writeln('— Diagnóstico de conectores —')
      ..writeln('sesión: ${activeTime.inMinutes} min activos · profundidad $_depth (${odometer.label}) · vistos $_viewed');
    if (_stats.isEmpty) b.writeln('(sin consultas todavía)');
    for (final s in _stats.values) {
      b.writeln('${s.connectorId}: ${s.fetches} consultas · ok ${(s.successRate * 100).round()}% · ${s.items} items · ${s.avgMillis} ms medios'
          '${s.parseErrors > 0 ? ' · ${s.parseErrors} errores de parseo' : ''}${s.lastError != null ? '\n    último error: ${s.lastError}' : ''}');
    }
    return b.toString();
  }

  // ───────────────────────── persistencia ─────────────────────────
  Map<String, dynamic> toJson() => {
        'lifetimeDepth': _lifetimeDepth + _depth,
        'lifetimeSeconds': _lifetimeSeconds + activeTime.inSeconds,
        'sessions': _sessions,
        'connectors': [for (final s in _stats.values) s.toJson()],
      };

  String toJsonString() => jsonEncode(toJson());

  void restore(Map<String, dynamic> j) {
    _lifetimeDepth = (j['lifetimeDepth'] as num?)?.toInt() ?? 0;
    _lifetimeSeconds = (j['lifetimeSeconds'] as num?)?.toInt() ?? 0;
    _sessions = (j['sessions'] as num?)?.toInt() ?? 0;
  }

  int get lifetimeDepth => _lifetimeDepth + _depth;

  Future<void> dispose() async {
    stopTicker();
    await _odoCtrl.close();
    await _restCtrl.close();
  }
}
