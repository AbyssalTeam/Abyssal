import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/telemetry/session_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

ConnectorReport rep(String c, {int items = 5, String? error, int ms = 100, int bytes = 1000, int status = 200, int parseErrors = 0}) =>
    ConnectorReport(connectorId: c, sourceId: 's', url: 'https://x.test', at: DateTime.utc(2026, 12, 16), httpStatus: status, bytes: bytes, items: items, millis: ms, error: error, parseErrors: parseErrors);

void main() {
  group('odómetro Planeta → Órbita → Espacio', () {
    test('zonas por profundidad y progreso dentro de cada zona', () {
      final t = SessionTracker(clock: FakeClock(), config: const SessionConfig(planetUntil: 10, orbitUntil: 30));
      t.start();
      expect(t.odometer.zone, equals(OdometerZone.planet));
      for (var i = 0; i < 5; i++) {
        t.onItemViewed(i);
      }
      expect(t.depth, equals(5));
      expect(t.odometer.progress, closeTo(0.5, 1e-9));
      expect(t.odometer.toNext, equals(5));
      for (var i = 5; i < 10; i++) {
        t.onItemViewed(i);
      }
      expect(t.odometer.zone, equals(OdometerZone.orbit));
      expect(t.odometer.label, equals('Órbita'));
      t.onItemViewed(19);
      expect(t.odometer.progress, closeTo(0.5, 1e-9));
      t.onItemViewed(29);
      expect(t.odometer.zone, equals(OdometerZone.space));
      expect(t.odometer.toNext, isNull);
      expect(t.odometer.progress, equals(1.0));
    });

    test('la profundidad es el máximo alcanzado (volver atrás no la reduce) y emite cambios', () async {
      final t = SessionTracker(clock: FakeClock());
      final seen = <int>[];
      t.odometerChanges.listen((r) => seen.add(r.depth));
      t.start();
      t.onItemViewed(0);
      t.onItemViewed(7);
      t.onItemViewed(3);
      t.onItemViewed(7);
      await Future<void>.delayed(Duration.zero);
      expect(t.depth, equals(8));
      expect(t.viewedCount, equals(4));
      expect(seen, equals([1, 8]));
    });
  });

  group('aviso de descanso', () {
    const cfg = SessionConfig(restEvery: Duration(minutes: 10), idleTimeout: Duration(minutes: 3), naturalBreak: Duration(minutes: 5), restSnooze: Duration(minutes: 4));

    test('avisa tras el tiempo de uso ACTIVO y vuelve a contar desde cero', () async {
      final clock = FakeClock();
      final t = SessionTracker(clock: clock, config: cfg);
      final got = <RestReminder>[];
      t.restReminders.listen(got.add);
      t.start();
      var i = 0;
      for (var m = 0; m < 9; m++) {
        clock.advance(const Duration(minutes: 1));
        t.onItemViewed(i++);
      }
      expect(got, isEmpty);
      clock.advance(const Duration(minutes: 1));
      t.onItemViewed(i++);
      await Future<void>.delayed(Duration.zero);
      expect(got, hasLength(1));
      expect(got.first.count, equals(1));
      expect(got.first.message, contains('10 min'));
      for (var m = 0; m < 5; m++) {
        clock.advance(const Duration(minutes: 1));
        t.onItemViewed(i++);
      }
      await Future<void>.delayed(Duration.zero);
      expect(got, hasLength(1));
    });

    test('el tiempo inactivo no cuenta y una pausa larga reinicia el aviso', () {
      final clock = FakeClock();
      final t = SessionTracker(clock: clock, config: cfg);
      t.start();
      t.onItemViewed(0);
      clock.advance(const Duration(minutes: 30)); // dejó el móvil
      expect(t.activeTime.inMinutes, lessThanOrEqualTo(3));
      expect(t.evaluateRest(), isNull);
      expect(t.sinceBreak, equals(Duration.zero)); // la pausa de 30 min cuenta como descanso
    });

    test('pause/resume no cuentan el tiempo en segundo plano; snooze reprograma', () {
      final clock = FakeClock();
      final t = SessionTracker(clock: clock, config: cfg);
      t.start();
      clock.advance(const Duration(minutes: 2));
      t.touch();
      t.pause();
      clock.advance(const Duration(minutes: 20));
      t.resume();
      expect(t.activeTime, equals(const Duration(minutes: 2)));
      t.snoozeRest();
      clock.advance(const Duration(minutes: 3));
      t.touch();
      clock.advance(const Duration(minutes: 2));
      expect(t.evaluateRest(), isNotNull); // 6 min de umbral reducido por snooze
    });
  });

  group('diagnóstico por conector', () {
    test('estadísticas, tasa de éxito, último error y tope de registros', () {
      final t = SessionTracker(clock: FakeClock(), config: const SessionConfig(maxRecordsPerConnector: 3));
      t.report(rep('rss', items: 4, ms: 100));
      t.report(rep('rss', items: 0, error: 'HTTP 403', status: 403, ms: 300));
      t.report(rep('json', items: 10, parseErrors: 2));
      final s = t.connectorStats['rss']!;
      expect(s.fetches, equals(2));
      expect(s.successRate, closeTo(0.5, 1e-9));
      expect(s.avgMillis, equals(200));
      expect(s.lastError, equals('HTTP 403'));
      expect(s.activeError, equals('HTTP 403'));
      expect(t.connectorStats['json']!.parseErrors, equals(2));
      for (var i = 0; i < 10; i++) {
        t.report(rep('rss'));
      }
      expect(s.activeError, isNull);
      expect(t.recordsFor('rss'), hasLength(3));
      final text = t.diagnosticsText();
      expect(text, contains('rss'));
      expect(text, contains('json'));
      expect(text, contains('último error: HTTP 403'));
    });

    test('toJson/restore conserva totales de por vida', () {
      final c = FakeClock();
      final a = SessionTracker(clock: c);
      a.start();
      a.onItemViewed(41);
      final b = SessionTracker(clock: c);
      b.restore(a.toJson());
      expect(b.lifetimeDepth, equals(42));
    });
  });
}
