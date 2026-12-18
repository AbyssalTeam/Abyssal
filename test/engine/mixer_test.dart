import 'dart:math';

import 'package:abyssal/engine/core/network.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/stream/flat_stream_mixer.dart';
import 'package:abyssal/engine/stream/preference_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

AbyssalItem mk(String id, {String src = 's1', ContentFormat f = ContentFormat.video16x9, OfflineState off = OfflineState.onlineOnly, Set<String> tags = const {}, String? author}) =>
    AbyssalItem(
      id: id, sourceId: src, adapterId: 'x', sourceName: src, title: 'item $id', canonicalUrl: 'https://t.test/$id', format: f,
      fetchedAt: DateTime.utc(2026, 12, 16), offline: off, tags: tags, author: author,
    );

List<AbyssalItem> many(String prefix, int n, {String src = 's1', ContentFormat f = ContentFormat.video16x9, OfflineState off = OfflineState.onlineOnly}) =>
    [for (var i = 0; i < n; i++) mk('$prefix$i', src: src, f: f, off: off)];

FlatStreamMixer make({int seed = 1, NetworkState net = NetworkState.wifi, MixerConfig config = const MixerConfig(), FakeClock? clock}) =>
    FlatStreamMixer(random: Random(seed), network: net, config: config, clock: clock ?? FakeClock());

List<ItemEntry> items(FlatStreamMixer m) => m.snapshot.entries.whereType<ItemEntry>().toList();

void main() {
  group('feed plano', () {
    test('mezcla varias fuentes sin repetir items y sin rachas largas de la misma fuente', () {
      final m = make(config: const MixerConfig(lookahead: 0)); // sin extensión automática: contamos solo lo pedido
      m.ingest('a', many('a', 20, src: 'a'));
      m.ingest('b', many('b', 20, src: 'b'));
      m.ingest('c', many('c', 20, src: 'c'));
      m.extend(30);
      final es = items(m);
      expect(es, hasLength(30));
      expect(es.map((e) => e.key).toSet(), hasLength(30));
      var run = 1, longest = 1;
      for (var i = 1; i < es.length; i++) {
        run = es[i].item.sourceId == es[i - 1].item.sourceId ? run + 1 : 1;
        if (run > longest) longest = run;
      }
      expect(longest, lessThanOrEqualTo(3));
      expect(es.map((e) => e.item.sourceId).toSet(), hasLength(3));
    });

    test('el peso de fuente inclina el reparto', () {
      final m = make(seed: 3);
      m.setSourceWeight('fav', 5);
      m.setSourceWeight('meh', 0.2);
      m.ingest('fav', many('f', 120, src: 'fav'));
      m.ingest('meh', many('m', 120, src: 'meh'));
      m.extend(40);
      final fav = items(m).where((e) => e.item.sourceId == 'fav').length;
      expect(fav, greaterThan(28));
    });

    test('la interacción local cambia la afinidad (sin red, solo en el dispositivo)', () {
      final m = make();
      final g = mk('g0', src: 'sa', f: ContentFormat.gallery, tags: {'arte'}, author: 'ana');
      final v = mk('v0', src: 'sb', f: ContentFormat.video16x9, tags: {'ruido'});
      expect(m.prefs.affinityOf(g), closeTo(0.5, 1e-9));
      for (var i = 0; i < 4; i++) {
        m.recordInteraction(g, Interaction.like);
        m.recordInteraction(v, Interaction.skip);
      }
      expect(m.prefs.affinityOf(mk('g9', src: 'sa', f: ContentFormat.gallery, tags: {'arte'})), greaterThan(0.65));
      expect(m.prefs.affinityOf(mk('v9', src: 'sb', f: ContentFormat.video16x9, tags: {'ruido'})), lessThan(0.4));
      m.ingest('sa', [mk('gx', src: 'sa', f: ContentFormat.gallery, tags: {'arte'})]);
      expect(m.snapshot.entries.whereType<ItemEntry>().first.item.affinity, greaterThan(0.65));
    });

    test('los items ya vistos (de sesiones anteriores) se despriorizan', () {
      final m = make(seed: 5, config: const MixerConfig(lookahead: 0));
      m.restore({'seen': [for (var i = 0; i < 10; i++) 'old$i']});
      m.ingest('a', [for (var i = 0; i < 10; i++) mk('old$i', src: 'a')]);
      m.ingest('b', [for (var i = 0; i < 10; i++) mk('new$i', src: 'b')]);
      m.extend(10);
      final seen = items(m).where((e) => e.item.id.startsWith('old')).length;
      expect(seen, lessThanOrEqualTo(3));
    });

    test('updateCursor garantiza lookahead por delante', () {
      final m = make(config: const MixerConfig(lookahead: 5));
      m.ingest('a', many('a', 30, src: 'a'));
      expect(m.snapshot.entries.length, greaterThanOrEqualTo(5));
      m.updateCursor(10);
      expect(m.snapshot.entries.length, greaterThanOrEqualTo(16));
    });

    test('updateItem sustituye en su sitio sin mover posiciones', () {
      final m = make();
      m.ingest('a', many('a', 10, src: 'a'));
      m.extend(6);
      final before = m.snapshot.entries.map((e) => e.key).toList();
      final target = items(m)[2].item;
      m.updateItem(target.copyWith(offline: OfflineState.vaulted));
      final after = m.snapshot.entries;
      expect(after.map((e) => e.key).toList(), equals(before));
      expect((after[2] as ItemEntry).item.offline, equals(OfflineState.vaulted));
    });

    test('emite RefillRequest cuando el pozo baja de lowWater, con enfriamiento', () async {
      final clock = FakeClock();
      final m = make(clock: clock, config: const MixerConfig(lowWater: 10, lookahead: 2));
      final reqs = <RefillRequest>[];
      m.refillRequests.listen(reqs.add);
      m.ingest('a', many('a', 5, src: 'a'));
      await Future<void>.delayed(Duration.zero);
      expect(reqs, hasLength(1));
      m.extend(1);
      await Future<void>.delayed(Duration.zero);
      expect(reqs, hasLength(1)); // enfriamiento
      clock.advance(const Duration(seconds: 10));
      m.extend(1);
      await Future<void>.delayed(Duration.zero);
      expect(reqs, hasLength(2));
    });
  });

  group('transición Online → Offline sin reiniciar el scroll', () {
    FlatStreamMixer withContent() {
      final m = make(config: const MixerConfig(lookahead: 3));
      m.ingest('a', many('on', 12, src: 'a'));
      m.ingest('b', many('off', 6, src: 'b', off: OfflineState.wifiCached));
      return m;
    }

    test('añade el marcador "Buceando..." SOLO al final y deja intacto lo entregado', () {
      final m = withContent();
      m.extend(5);
      m.updateCursor(2);
      final before = m.snapshot.entries.map((e) => e.key).toList();
      final rev = m.snapshot.revision;
      m.setNetwork(NetworkState.offline);
      final after = m.snapshot.entries;
      expect(after.map((e) => e.key).take(before.length).toList(), equals(before));
      final marker = after[before.length];
      expect(marker, isA<MarkerEntry>());
      expect((marker as MarkerEntry).label, equals('Buceando...'));
      expect(marker.kind, equals(MarkerKind.diving));
      expect(m.snapshot.revision, greaterThan(rev));
      expect(m.cursor, equals(2)); // el cursor del lector no se toca
    });

    test('offline solo entrega contenido con copia local', () {
      final m = withContent();
      m.extend(4);
      final n0 = m.snapshot.entries.length;
      m.setNetwork(NetworkState.offline);
      m.extend(3);
      final tail = m.snapshot.entries.skip(n0 + 1).whereType<ItemEntry>().toList();
      expect(tail, isNotEmpty);
      expect(tail.every((e) => e.item.isOfflineCapable), isTrue);
      expect(m.isAvailable(mk('z')), isFalse);
      expect(m.isAvailable(mk('z', off: OfflineState.vaulted)), isTrue);
    });

    test('al volver la red: marcador de superficie y el pozo online vuelve a ser elegible', () {
      final m = withContent();
      m.setNetwork(NetworkState.offline);
      m.setNetwork(NetworkState.wifi);
      final kinds = m.snapshot.entries.whereType<MarkerEntry>().map((e) => e.kind).toList();
      expect(kinds, equals([MarkerKind.diving, MarkerKind.surfacing]));
      final before = m.snapshot.entries.length;
      m.extend(6);
      expect(m.snapshot.entries.length, greaterThan(before));
    });

    test('wifi ↔ datos móviles no inserta marcadores', () {
      final m = withContent();
      m.setNetwork(NetworkState.cellular);
      m.setNetwork(NetworkState.wifi);
      expect(m.snapshot.entries.whereType<MarkerEntry>(), isEmpty);
    });

    test('arrancar sin red empieza con el marcador', () {
      final m = make(net: NetworkState.offline);
      expect(m.snapshot.entries.single, isA<MarkerEntry>());
    });

    test('offline agotado: recicla lo ya visto (con ocurrencia) y luego un único marcador de fin', () {
      final m = make(config: const MixerConfig(recycleGap: 2, lookahead: 1));
      m.ingest('b', many('off', 5, src: 'b', off: OfflineState.vaulted));
      m.setNetwork(NetworkState.offline);
      m.extend(40);
      final es = m.snapshot.entries.whereType<ItemEntry>().toList();
      expect(es.where((e) => e.recycled), isNotEmpty);
      expect(es.map((e) => e.key).toSet(), hasLength(es.length)); // las claves siguen siendo únicas
      expect(es.every((e) => e.item.isOfflineCapable), isTrue);

      final m2 = make(config: const MixerConfig(lookahead: 1));
      m2.ingest('b', many('off', 2, src: 'b', off: OfflineState.vaulted));
      m2.setNetwork(NetworkState.offline);
      m2.extend(30);
      m2.extend(30);
      expect(m2.snapshot.entries.whereType<MarkerEntry>().where((e) => e.kind == MarkerKind.endOfPool), hasLength(1));
    });

    test('emite snapshots por el stream en cada cambio', () async {
      final m = withContent();
      final revs = <int>[];
      m.snapshots.listen((s) => revs.add(s.revision));
      m.setNetwork(NetworkState.offline);
      m.extend(1);
      await Future<void>.delayed(Duration.zero);
      expect(revs, isNotEmpty);
      for (var i = 1; i < revs.length; i++) {
        expect(revs[i], greaterThan(revs[i - 1]));
      }
    });
  });

  group('persistencia', () {
    test('toJson/restore conserva preferencias, pesos y vistos', () {
      final a = make();
      a.setSourceWeight('x', 2.5);
      for (var i = 0; i < 3; i++) {
        a.recordInteraction(mk('i$i', f: ContentFormat.gallery, tags: {'t'}), Interaction.like);
      }
      final b = make();
      b.restore(a.toJson());
      expect(b.prefs.formatBias['gallery'], equals(a.prefs.formatBias['gallery']));
      expect(b.toJson()['weights'], equals({'x': 2.5}));
    });
  });
}
