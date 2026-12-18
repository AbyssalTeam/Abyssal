import 'dart:convert';
import 'dart:io';

import 'package:abyssal/engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

late Directory tmp;

const feed = '''<?xml version="1.0"?><rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/"><channel><title>Blog de Prueba</title>
<item><title>Foto 1</title><link>https://blog.test/f1</link><media:thumbnail url="https://cdn.test/f1.jpg"/><description>Una foto</description></item>
<item><title>Foto 2</title><link>https://blog.test/f2</link><media:thumbnail url="https://cdn.test/f2.jpg"/><description>Otra</description></item>
<item><title>Clip</title><link>https://blog.test/c1</link><media:content url="https://cdn.test/c1.mp4" type="video/mp4" width="1920" height="1080"/><media:thumbnail url="https://cdn.test/c1.jpg"/></item>
</channel></rss>''';

FakeHttpGateway world() => FakeHttpGateway({
      'https://blog.test/feed.xml': FakeResp.xml(feed),
      'https://blog.test/': FakeResp.html('<link rel="alternate" type="application/rss+xml" href="/feed.xml">'),
      'https://cdn.test/f1.jpg': FakeResp.bytes(800),
      'https://cdn.test/f2.jpg': FakeResp.bytes(800),
      'https://cdn.test/c1.jpg': FakeResp.bytes(800),
      'https://cdn.test/c1.mp4': FakeResp.bytes(4000),
    });

AbyssalEngine make(FakeHttpGateway http, {ManualNetworkMonitor? net, String sub = 'e'}) => AbyssalEngine(
      http: http,
      network: net ?? ManualNetworkMonitor(NetworkState.wifi),
      clock: FakeClock(),
      dirs: EngineDirs(data: Directory('${tmp.path}/$sub/data'), cache: Directory('${tmp.path}/$sub/cache')),
    );

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('abyssal_engine_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('AbyssalEngine (integración)', () {
    test('arranca con las fuentes por defecto y registra los 5 conectores', () async {
      final e = make(world());
      await e.init();
      expect(e.sources.map((s) => s.id), contains('p_bsky_discover'));
      expect(e.registry.adapters.map((a) => a.id).toSet(), equals({'json', 'atom_youtube', 'rss', 'html_comics', 'dynamic'}));
      expect(e.tracker.depth, equals(0));
      await e.dispose();
    });

    test('pegar un enlace: detecta, añade la fuente y el feed se llena', () async {
      final e = make(world());
      await e.init();
      final res = await e.addSource('blog.test');
      expect(res.found, isTrue);
      expect(res.descriptor!.adapterId, equals('rss'));
      expect(res.descriptor!.name, equals('Blog de Prueba'));
      expect(e.sources.any((s) => s.name == 'Blog de Prueba'), isTrue);
      final items = e.snapshot.entries.whereType<ItemEntry>().toList();
      expect(items, hasLength(3));
      expect(items.map((i) => i.item.format).toSet(), equals({ContentFormat.gallery, ContentFormat.video16x9}));
      // pegar lo mismo otra vez no duplica
      await e.addSource('https://blog.test/');
      expect(e.sources.where((s) => s.name == 'Blog de Prueba'), hasLength(1));
      await e.dispose();
    });

    test('flujo completo: ver, like, Bóveda, plan de reproducción y telemetría por conector', () async {
      final e = make(world());
      await e.init();
      await e.addSource('blog.test');
      e.onVisible(0);
      e.onVisible(1);
      expect(e.tracker.depth, equals(2));
      final clip = e.snapshot.entries.whereType<ItemEntry>().map((i) => i.item).firstWhere((i) => i.format == ContentFormat.video16x9);
      final plan = e.playbackFor(clip);
      expect(plan.mode, equals(PlaybackMode.direct));
      expect(plan.url, equals('https://cdn.test/c1.mp4'));
      await e.like(clip);
      expect(e.isLiked(clip.id), isTrue);
      final r = await e.vaultItem(clip);
      expect(r.status, equals(VaultStatus.complete));
      expect(e.playbackFor(r.item).url, isNot(startsWith('http'))); // reproduce el archivo local
      final inFeed = e.snapshot.entries.whereType<ItemEntry>().firstWhere((i) => i.item.id == clip.id).item;
      expect(inFeed.offline, equals(OfflineState.vaulted));
      expect(e.tracker.connectorStats['rss'], isNotNull);
      expect(e.tracker.diagnosticsText(), contains('rss'));
      await e.dispose();
    });

    test('Online → Offline: marcador "Buceando..." sin alterar lo ya entregado, y la Bóveda sigue disponible', () async {
      final net = ManualNetworkMonitor(NetworkState.wifi);
      final e = make(world(), net: net);
      await e.init();
      await e.addSource('blog.test');
      final clip = e.snapshot.entries.whereType<ItemEntry>().map((i) => i.item).firstWhere((i) => i.format == ContentFormat.video16x9);
      await e.vaultItem(clip);
      final before = e.snapshot.entries.map((x) => x.key).toList();
      net.set(NetworkState.offline);
      await Future<void>.delayed(Duration.zero);
      final after = e.snapshot.entries;
      expect(after.map((x) => x.key).take(before.length).toList(), equals(before));
      expect(after.whereType<MarkerEntry>().map((m) => m.label), contains('Buceando...'));
      final tail = after.skip(before.length).whereType<ItemEntry>().toList();
      expect(tail.every((t) => t.item.isOfflineCapable), isTrue);
      await e.dispose();
    });

    test('onVisible offline no dispara resolveItem ni marca resolved', () async {
      final http = world()
        ..routes['https://blog.test/feed.xml'] = FakeResp.xml(
            '<?xml version="1.0"?><rss version="2.0"><channel><title>Solo Texto</title>'
            '<item><title>Post</title><link>https://txt.test/p1</link><description>Un texto largo sin imagen</description></item>'
            '</channel></rss>')
        ..routes['https://blog.test/'] = FakeResp.html('<link rel="alternate" type="application/rss+xml" href="/feed.xml">');
      final net = ManualNetworkMonitor(NetworkState.wifi);
      final e = make(http, net: net);
      await e.init();
      await e.addSource('blog.test');
      net.set(NetworkState.offline);
      http.gets.clear();
      e.onVisible(0);
      await Future<void>.delayed(Duration.zero);
      expect(http.gets, isEmpty);
      final item = e.snapshot.entries.whereType<ItemEntry>().first.item;
      expect(item.extra['resolved'], isNot(true));
      await e.dispose();
    });

    test('backup .json: exporta fuentes+likes+bóveda y otra instalación los importa sin duplicar', () async {
      final http = world();
      final a = make(http, sub: 'A');
      await a.init();
      await a.addSource('blog.test');
      final clip = a.snapshot.entries.whereType<ItemEntry>().map((i) => i.item).firstWhere((i) => i.format == ContentFormat.video16x9);
      await a.like(clip);
      await a.vaultItem(clip);
      final backup = a.exportBackup();
      expect((jsonDecode(backup) as Map)['format'], equals('abyssal-backup'));
      expect(backup, isNot(contains(tmp.path)));

      final b = make(http, sub: 'B');
      await b.init();
      final rep = await b.importBackup(backup, rehydrate: true);
      expect(rep.added, equals(1));
      expect(rep.rehydrated, equals(1));
      expect(b.sources.any((s) => s.name == 'Blog de Prueba'), isTrue);
      expect(b.isLiked(clip.id), isTrue);
      expect(b.vault.stateOf(clip.id), equals(OfflineState.vaulted));
      final again = await b.importBackup(backup);
      expect(again.added, equals(0));
      expect(b.sources.where((s) => s.name == 'Blog de Prueba'), hasLength(1));
      var threw = false;
      try {
        await b.importBackup('{"format":"otra-cosa"}');
      } on FormatException {
        threw = true;
      }
      expect(threw, isTrue);
      await a.dispose();
      await b.dispose();
    });

    test('el estado persiste entre reinicios (fuentes, likes, preferencias)', () async {
      final http = world();
      final a = make(http);
      await a.init();
      await a.addSource('blog.test');
      final it = a.snapshot.entries.whereType<ItemEntry>().first.item;
      await a.like(it);
      await a.dispose();

      final b = make(http);
      await b.init();
      expect(b.sources.any((s) => s.name == 'Blog de Prueba'), isTrue);
      expect(b.isLiked(it.id), isTrue);
      expect(b.mixer.prefs.formatBias, isNotEmpty);
      expect(b.snapshot.entries.whereType<ItemEntry>(), isNotEmpty); // el feed arranca con lo último visto
      await b.dispose();
    });

    test('extractor dinámico registrado en caliente funciona y se persiste', () async {
      final http = world();
      http.routes['https://site.test/list'] = FakeResp.html('<div class="c"><a href="/1">Elemento uno</a><img src="https://site.test/1.jpg"></div>');
      final e = make(http);
      await e.init();
      expect(
          e.addExtractorSpec(const ExtractorSpec(
              id: 'site_test', name: 'Site Test', match: r'^https://site\.test/', mode: 'html', items: '.c', fields: {'title': 'a@text', 'url': 'a@href', 'image': 'img@src'}, allowHosts: ['site.test'])),
          isEmpty);
      final res = await e.addSource('https://site.test/list');
      expect(res.descriptor!.adapterId, equals('dynamic'));
      expect(res.result!.items.single.title, equals('Elemento uno'));
      await e.save();
      final e2 = make(http);
      await e2.init();
      expect(e2.dynamicExtractor.specs.map((s) => s.id), contains('site_test'));
      await e.dispose();
      await e2.dispose();
    });
  });
}
