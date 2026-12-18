import 'package:abyssal/engine/adapters.dart';
import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

SourceDescriptor desc(String adapter, String endpoint, {Map<String, dynamic> params = const {}}) =>
    SourceDescriptor(id: 'src1', adapterId: adapter, url: endpoint, endpoint: endpoint, name: 'Fuente', params: params);

AdapterContext ctxFor(FakeHttpGateway http) => AdapterContext(http: http, clock: FakeClock());

final rssXml = '''<?xml version="1.0"?>
<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/" xmlns:dc="http://purl.org/dc/elements/1.1/"><channel><title>Mi Blog</title>
<item><title>Vídeo corto</title><link>https://blog.test/v1</link><pubDate>Tue, 15 Dec 2026 10:00:00 +0000</pubDate>
  <media:content url="https://cdn.test/v1.mp4" type="video/mp4" width="720" height="1280"/><media:thumbnail url="https://cdn.test/v1.jpg"/></item>
<item><title>Galería</title><link>https://blog.test/g1</link><description><![CDATA[<p>Fotos</p><img src="https://cdn.test/a.jpg"><img src="https://cdn.test/b.jpg">]]></description><category>fotos</category></item>
<item><title>Solo texto</title><link>https://blog.test/t1</link><dc:creator>Ana</dc:creator><description>Un texto largo sin imágenes. ${'x' * 300}</description></item>
<item><title>En YouTube</title><link>https://www.youtube.com/watch?v=dQw4w9WgXcQ</link></item>
</channel></rss>''';

const atomYt = '''<?xml version="1.0"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
<title>Canal Test</title>
<entry><id>yt:video:AAAAAAAAAAA</id><yt:videoId>AAAAAAAAAAA</yt:videoId><title>Largo</title>
 <link rel="alternate" href="https://www.youtube.com/watch?v=AAAAAAAAAAA"/><author><name>Canal Test</name></author>
 <published>2026-12-10T12:00:00+00:00</published>
 <media:group><media:thumbnail url="https://i.ytimg.com/vi/AAAAAAAAAAA/hqdefault.jpg" width="480" height="360"/><media:description>Descripción larga</media:description></media:group></entry>
<entry><id>yt:video:BBBBBBBBBBB</id><yt:videoId>BBBBBBBBBBB</yt:videoId><title>Corto</title>
 <link rel="alternate" href="https://www.youtube.com/shorts/BBBBBBBBBBB"/><author><name>Canal Test</name></author>
 <published>2026-12-11T12:00:00+00:00</published></entry>
</feed>''';

void main() {
  group('RssAdapter', () {
    test('clasifica vídeo vertical, galería, texto y embed de YouTube', () async {
      final http = FakeHttpGateway({'https://blog.test/feed.xml': FakeResp.xml(rssXml)});
      final res = await const RssAdapter().fetch(desc('rss', 'https://blog.test/feed.xml'), ctxFor(http));
      expect(res.title, equals('Mi Blog'));
      expect(res.items, hasLength(4));
      final v = res.items[0];
      expect(v.format, equals(ContentFormat.video9x16));
      expect(v.aspectRatio, closeTo(0.5625, 0.001));
      expect(v.video!.kind, equals(MediaKind.video));
      expect(v.publishedAt, equals(DateTime.utc(2026, 12, 15, 10)));
      final g = res.items[1];
      expect(g.format, equals(ContentFormat.gallery));
      expect(g.pages.length, greaterThanOrEqualTo(2));
      expect(g.tags, contains('fotos'));
      final t = res.items[2];
      expect(t.format, equals(ContentFormat.textPost));
      expect(t.author, equals('Ana'));
      final y = res.items[3];
      expect(y.format, equals(ContentFormat.video16x9));
      expect(y.video!.kind, equals(MediaKind.embed));
      expect(y.video!.provider, equals('youtube'));
      expect(y.thumbnail!.url, contains('i.ytimg.com/vi/dQw4w9WgXcQ'));
    });

    test('autodescubre el feed desde el HTML y reporta fallos sin lanzar', () async {
      final http = FakeHttpGateway({
        'https://blog.test/': FakeResp.html('<html><head><link rel="alternate" type="application/rss+xml" href="/feed.xml"></head></html>'),
        'https://blog.test/feed.xml': FakeResp.xml(rssXml),
      });
      final d = await const RssAdapter().configure(Uri.parse('https://blog.test/'), 's', ctxFor(http));
      expect(d, isNotNull);
      expect(d!.endpoint, equals('https://blog.test/feed.xml'));
      final none = await const RssAdapter().configure(Uri.parse('https://nada.test/'), 's', ctxFor(FakeHttpGateway()));
      expect(none, isNull);
    });

    test('XML inválido → vacío + parseErrors', () async {
      final http = FakeHttpGateway({'https://blog.test/feed.xml': FakeResp.xml('<rss><channel><item>')});
      final ctx = ctxFor(http);
      final res = await const RssAdapter().fetch(desc('rss', 'https://blog.test/feed.xml'), ctx);
      expect(res.items, isEmpty);
      expect(ctx.trace.parseErrors, equals(1));
    });
  });

  group('AtomYoutubeAdapter', () {
    test('canal: 16:9 normal y 9:16 para Shorts, con embed oficial', () async {
      final feed = 'https://www.youtube.com/feeds/videos.xml?channel_id=UC1234567890123456789012';
      final http = FakeHttpGateway({feed: FakeResp.xml(atomYt)});
      final res = await const AtomYoutubeAdapter().fetch(desc('atom_youtube', feed), ctxFor(http));
      expect(res.title, equals('Canal Test'));
      expect(res.items, hasLength(2));
      expect(res.items[0].format, equals(ContentFormat.video16x9));
      expect(res.items[0].video!.providerId, equals('AAAAAAAAAAA'));
      expect(res.items[0].author, equals('Canal Test'));
      expect(res.items[1].format, equals(ContentFormat.video9x16));
      expect(res.items[1].aspectRatio, closeTo(0.5625, 0.001));
    });

    test('configure: @handle → resuelve channel_id desde la página', () async {
      final http = FakeHttpGateway({
        'https://www.youtube.com/@canal': FakeResp.html('<link rel="alternate" type="application/rss+xml" href="https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv">'),
      });
      final d = await const AtomYoutubeAdapter().configure(Uri.parse('https://www.youtube.com/@canal'), 's', ctxFor(http));
      expect(d!.endpoint, equals('https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv'));
    });

    test('configure: vídeo suelto, playlist y enlace corto', () async {
      final c = ctxFor(FakeHttpGateway());
      final v = await const AtomYoutubeAdapter().configure(Uri.parse('https://youtu.be/dQw4w9WgXcQ'), 's', c);
      expect(v!.params['video'], equals('dQw4w9WgXcQ'));
      final p = await const AtomYoutubeAdapter().configure(Uri.parse('https://www.youtube.com/playlist?list=PL123'), 's', c);
      expect(p!.endpoint, contains('playlist_id=PL123'));
      final s = await const AtomYoutubeAdapter().configure(Uri.parse('https://www.youtube.com/shorts/dQw4w9WgXcQ'), 's', c);
      expect(s!.params['short'], isTrue);
    });
  });

  group('JsonListingAdapter', () {
    test('reddit: galería ordenada, vídeo vertical y texto', () async {
      final listing = {
        'data': {
          'children': [
            {
              'data': {
                'id': 'g1', 'title': 'Galería &amp; más', 'permalink': '/r/pics/comments/g1/x/', 'subreddit': 'pics', 'is_gallery': true,
                'gallery_data': {'items': [{'media_id': 'b'}, {'media_id': 'a'}]},
                'media_metadata': {
                  'a': {'s': {'u': 'https://i.redd.it/a.jpg?x=1&amp;y=2', 'x': 800, 'y': 600}},
                  'b': {'s': {'u': 'https://i.redd.it/b.jpg', 'x': 800, 'y': 600}},
                },
              }
            },
            {
              'data': {
                'id': 'v1', 'title': 'Clip', 'permalink': '/r/videos/comments/v1/x/', 'is_video': true,
                'secure_media': {'reddit_video': {'hls_url': 'https://v.redd.it/v1/HLSPlaylist.m3u8', 'fallback_url': 'https://v.redd.it/v1/DASH_720.mp4', 'width': 720, 'height': 1280}},
              }
            },
            {'data': {'id': 't1', 'title': 'Pregunta', 'permalink': '/r/ask/comments/t1/x/', 'selftext': 'Cuerpo del post', 'over_18': true}},
          ]
        }
      };
      final http = FakeHttpGateway({'https://www.reddit.com/r/mix.json': FakeResp.json(listing)});
      final res = await const JsonListingAdapter().fetch(desc('json', 'https://www.reddit.com/r/mix.json', params: {'profile': 'reddit'}), ctxFor(http));
      expect(res.items, hasLength(3));
      final g = res.items[0];
      expect(g.format, equals(ContentFormat.gallery));
      expect(g.title, equals('Galería & más'));
      expect(g.pages.map((p) => p.url).toList(), equals(['https://i.redd.it/b.jpg', 'https://i.redd.it/a.jpg?x=1&y=2']));
      expect(g.tags, contains('pics'));
      final v = res.items[1];
      expect(v.format, equals(ContentFormat.video9x16));
      expect(v.video!.kind, equals(MediaKind.hls));
      final t = res.items[2];
      expect(t.format, equals(ContentFormat.textPost));
      expect(t.extra['nsfw'], isTrue);
      expect(t.body, equals('Cuerpo del post'));
    });

    test('bluesky: imágenes, vídeo y enlace externo', () async {
      final feed = {
        'feed': [
          {'post': {'uri': 'at://did:plc:x/app.bsky.feed.post/3k1', 'author': {'handle': 'ana.bsky.social', 'displayName': 'Ana'}, 'record': {'text': 'Mis fotos', 'createdAt': '2026-12-15T10:00:00Z'},
            'embed': {r'$type': 'app.bsky.embed.images#view', 'images': [{'fullsize': 'https://cdn.bsky.app/1.jpg', 'thumb': 'https://cdn.bsky.app/1t.jpg', 'aspectRatio': {'width': 1000, 'height': 1500}}]}}},
          {'post': {'uri': 'at://did:plc:x/app.bsky.feed.post/3k2', 'author': {'handle': 'bob.bsky.social'}, 'record': {'text': 'Vídeo'},
            'embed': {r'$type': 'app.bsky.embed.video#view', 'playlist': 'https://video.bsky.app/a/playlist.m3u8', 'thumbnail': 'https://video.bsky.app/a/thumb.jpg', 'aspectRatio': {'width': 1080, 'height': 1920}}}},
          {'post': {'uri': 'at://did:plc:x/app.bsky.feed.post/3k3', 'author': {'handle': 'c.bsky.social'}, 'record': {'text': 'Solo texto'}}},
        ]
      };
      final ep = 'https://public.api.bsky.app/xrpc/app.bsky.feed.getFeed?feed=x&limit=50';
      final http = FakeHttpGateway({ep: FakeResp.json(feed)});
      final res = await const JsonListingAdapter().fetch(desc('json', ep, params: {'profile': 'bluesky'}), ctxFor(http));
      expect(res.items, hasLength(3));
      expect(res.items[0].format, equals(ContentFormat.gallery));
      expect(res.items[0].aspectRatio, closeTo(0.6667, 0.001));
      expect(res.items[0].canonicalUrl, equals('https://bsky.app/profile/ana.bsky.social/post/3k1'));
      expect(res.items[1].format, equals(ContentFormat.video9x16));
      expect(res.items[1].video!.kind, equals(MediaKind.hls));
      expect(res.items[2].format, equals(ContentFormat.textPost));
    });

    test('mastodon, lemmy y hn', () async {
      final masto = [
        {'url': 'https://m.test/@a/1', 'content': '<p>Hola <b>mundo</b></p>', 'account': {'acct': 'a'}, 'created_at': '2026-12-15T10:00:00Z',
          'media_attachments': [{'type': 'video', 'url': 'https://m.test/v.mp4', 'preview_url': 'https://m.test/p.jpg', 'meta': {'original': {'width': 1280, 'height': 720}}}]},
        {'url': 'https://m.test/@a/2', 'content': '<p>Foto</p>', 'account': {'acct': 'a'}, 'media_attachments': [{'type': 'image', 'url': 'https://m.test/i.jpg'}]},
      ];
      final lemmy = {'posts': [{'post': {'name': 'Meme', 'url': 'https://i.test/m.png', 'ap_id': 'https://l.test/post/1'}, 'community': {'name': 'memes'}}]};
      final hn = {'hits': [{'title': 'Noticia', 'objectID': '42', 'url': 'https://n.test/x', 'author': 'pg', 'points': 99}, {'title': 'Ask HN', 'objectID': '43'}]};
      final http = FakeHttpGateway({
        'https://m.test/api/v1/trends/statuses': FakeResp.json(masto),
        'https://l.test/api/v3/post/list?type_=All': FakeResp.json(lemmy),
        'https://hn.algolia.com/api/v1/search?tags=front_page': FakeResp.json(hn),
      });
      const a = JsonListingAdapter();
      final m = await a.fetch(desc('json', 'https://m.test/api/v1/trends/statuses', params: {'profile': 'mastodon'}), ctxFor(http));
      expect(m.items[0].format, equals(ContentFormat.video16x9));
      expect(m.items[0].title, equals('Hola mundo'));
      expect(m.items[1].format, equals(ContentFormat.gallery));
      final l = await a.fetch(desc('json', 'https://l.test/api/v3/post/list?type_=All', params: {'profile': 'lemmy'}), ctxFor(http));
      expect(l.items.single.format, equals(ContentFormat.gallery));
      expect(l.items.single.author, equals('!memes'));
      final h = await a.fetch(desc('json', 'https://hn.algolia.com/api/v1/search?tags=front_page', params: {'profile': 'hn'}), ctxFor(http));
      expect(h.items, hasLength(2));
      expect(h.items[1].canonicalUrl, equals('https://news.ycombinator.com/item?id=43'));
    });

    test('reddit anónimo bloqueado (403) → vacío con nota, sin lanzar', () async {
      final http = FakeHttpGateway({'https://www.reddit.com/r/x.json': FakeResp.html('blocked', status: 403)});
      final ctx = ctxFor(http);
      final res = await const JsonListingAdapter().fetch(desc('json', 'https://www.reddit.com/r/x.json', params: {'profile': 'reddit'}), ctx);
      expect(res.items, isEmpty);
      expect(ctx.trace.lastStatus, equals(403));
    });
  });

  group('HtmlComicsAdapter', () {
    test('serie: un capítulo por enlace, el último primero, con portada', () async {
      const html = '''<html><head><title>Mi Manga</title><meta property="og:title" content="Mi Manga"><meta property="og:image" content="https://cdn.test/cover.jpg"></head>
      <body><h1>Mi Manga</h1><ul><li><a href="/manga/x/chapter-3">Capítulo 3</a></li><li><a href="/manga/x/chapter-1">Capítulo 1</a></li><li><a href="/manga/x/chapter-2">Capítulo 2</a></li></ul></body></html>''';
      final http = FakeHttpGateway({'https://manga.test/manga/x': FakeResp.html(html)});
      final res = await const HtmlComicsAdapter().fetch(desc('html_comics', 'https://manga.test/manga/x'), ctxFor(http));
      expect(res.title, equals('Mi Manga'));
      expect(res.items.map((i) => i.extra['chapter']).toList(), equals([3.0, 2.0, 1.0]));
      expect(res.items.first.format, equals(ContentFormat.comicChapter));
      expect(res.items.first.canonicalUrl, equals('https://manga.test/manga/x/chapter-3'));
      expect(res.items.first.thumbnail!.url, equals('https://cdn.test/cover.jpg'));
      expect(res.items.first.pages, isEmpty); // se resuelven al verlo
    });

    test('capítulo: secuencia ordenada aunque el DOM esté desordenado y con lazy-load', () async {
      final order = [7, 1, 3, 2, 10, 5, 4, 6, 9, 8];
      final imgs = order.map((n) => '<img src="data:image/gif;base64,R0lGOD" data-src="https://cdn.test/ch1/page-${n.toString().padLeft(2, '0')}.jpg" width="800" height="1200">').join();
      final html = '<html><head><title>Cap 1</title></head><body><img src="https://cdn.test/logo.png"><div class="reader">$imgs</div><div class="ads"><img src="https://cdn.test/ad.jpg" width="300" height="250"></div></body></html>';
      final http = FakeHttpGateway({'https://manga.test/x/chapter-1': FakeResp.html(html)});
      final res = await const HtmlComicsAdapter().fetch(desc('html_comics', 'https://manga.test/x/chapter-1'), ctxFor(http));
      final it = res.items.single;
      expect(it.format, equals(ContentFormat.comicChapter));
      expect(it.pages, hasLength(10));
      expect(it.pages.first.url, equals('https://cdn.test/ch1/page-01.jpg'));
      expect(it.pages.last.url, equals('https://cdn.test/ch1/page-10.jpg'));
      expect(it.aspectRatio, closeTo(800 / 1200, 0.001));
      expect(it.pages.any((p) => p.url.contains('logo') || p.url.contains('ad.jpg')), isFalse);
    });

    test('puerta de calidad: enlaces de pie de página NO son contenido', () async {
      const html = '''<html><body><div><a href="/a">Publicidad</a><a href="/b">Soluciones empresariales</a><a href="/c">Todo sobre Google</a>
        <a href="/d">Google.com in English</a><a href="/e">Privacidad</a><a href="/f">Condiciones</a></div></body></html>''';
      final http = FakeHttpGateway({'https://g.test/': FakeResp.html(html)});
      final res = await const HtmlComicsAdapter().fetch(desc('html_comics', 'https://g.test/'), ctxFor(http));
      expect(res.items, isEmpty);
    });

    test('rejilla de tarjetas con imágenes → galerías', () async {
      final cards = List.generate(5, (i) => '<article class="card"><a href="/p/$i"><img src="https://cdn.test/t$i.jpg"><h3>Proyecto número $i</h3></a></article>').join();
      final http = FakeHttpGateway({'https://art.test/': FakeResp.html('<html><body>$cards</body></html>')});
      final res = await const HtmlComicsAdapter().fetch(desc('html_comics', 'https://art.test/'), ctxFor(http));
      expect(res.items, hasLength(5));
      expect(res.items.first.format, equals(ContentFormat.gallery));
      expect(res.items.first.canonicalUrl, equals('https://art.test/p/0'));
    });
  });

  group('DynamicExtractorAdapter', () {
    const htmlSpec = ExtractorSpec(
      id: 'galeria_test', name: 'Galería Test', match: r'^https://site\.test/', mode: 'html', items: '.card',
      fields: {'title': '.t@text', 'url': 'a@href', 'image': 'img@data-src || img@src', 'pages': '.p img@src'},
      allowHosts: ['site.test'],
    );

    test('html: extrae por selectores y descarta hosts no permitidos', () async {
      const page = '''<div class="card"><a href="/g/1"><span class="t">Uno</span></a><img data-src="https://site.test/1.jpg"></div>
        <div class="card"><a href="https://evil.test/x"><span class="t">Malo</span></a></div>
        <div class="card"><a href="/g/2"><span class="t">Dos</span></a><img src="https://site.test/2.jpg"><div class="p"><img src="https://site.test/2a.jpg"><img src="https://evil.test/2b.jpg"><img src="https://site.test/2c.jpg"></div></div>''';
      final http = FakeHttpGateway({'https://site.test/list': FakeResp.html(page)});
      final ad = DynamicExtractorAdapter([htmlSpec]);
      expect(ad.match(Uri.parse('https://site.test/list')), greaterThan(0.9));
      expect(ad.match(Uri.parse('https://otro.test/list')), equals(0));
      final d = await ad.configure(Uri.parse('https://site.test/list'), 's', ctxFor(http));
      final res = await ad.fetch(d!, ctxFor(http));
      expect(res.items.map((i) => i.title).toList(), equals(['Uno', 'Dos']));
      expect(res.items[0].thumbnail!.url, equals('https://site.test/1.jpg'));
      expect(res.items[1].pages.map((p) => p.url).toList(), equals(['https://site.test/2a.jpg', 'https://site.test/2c.jpg']));
    });

    test('json: rutas con [*] y alternativas', () async {
      const spec = ExtractorSpec(
        id: 'api_test', name: 'API Test', match: r'api\.test', mode: 'json', items: 'data.items',
        fields: {'title': 'name || title', 'url': 'link', 'image': 'media.cover'}, allowHosts: ['api.test'],
      );
      final http = FakeHttpGateway({'https://api.test/x': FakeResp.json({'data': {'items': [{'title': 'A', 'link': 'https://api.test/a', 'media': {'cover': 'https://api.test/a.jpg'}}, {'name': 'B', 'link': 'https://api.test/b'}]}})});
      final ad = DynamicExtractorAdapter([spec]);
      final d = await ad.configure(Uri.parse('https://api.test/x'), 's', ctxFor(http));
      final res = await ad.fetch(d!, ctxFor(http));
      expect(res.items.map((i) => i.title).toList(), equals(['A', 'B']));
      expect(res.items[0].format, equals(ContentFormat.gallery));
      expect(res.items[1].format, equals(ContentFormat.textPost));
    });

    test('validación rechaza recetas inseguras o incompletas', () {
      final ad = DynamicExtractorAdapter();
      expect(ad.addSpec(htmlSpec), isEmpty);
      expect(ad.specs, hasLength(1));
      const bad = ExtractorSpec(id: 'X!', name: 'x', match: '(', mode: 'js', items: '', fields: {'foo': 'a'}, allowHosts: [], maxItems: 99999, maxBytes: 1);
      final errs = ad.addSpec(bad);
      expect(errs.length, greaterThanOrEqualTo(6));
      expect(ad.specs, hasLength(1));
    });

    test('bloquea la consulta si el host no está permitido', () async {
      final http = FakeHttpGateway();
      final ad = DynamicExtractorAdapter([htmlSpec]);
      final res = await ad.fetch(desc('dynamic', 'https://evil.test/list', params: {'specId': 'galeria_test'}), ctxFor(http));
      expect(res.items, isEmpty);
      expect(http.gets, isEmpty);
    });
  });

  group('AdapterRegistry', () {
    AdapterRegistry make(FakeHttpGateway http, [ConnectorLogSink sink = const NullSink()]) {
      final r = AdapterRegistry(http: http, clock: FakeClock(), sink: sink);
      r.register(const JsonListingAdapter());
      r.register(const AtomYoutubeAdapter());
      r.register(const RssAdapter());
      r.register(const HtmlComicsAdapter());
      return r;
    }

    test('normaliza entradas del usuario', () {
      expect(AdapterRegistry.normalize('r/gifs').toString(), equals('https://www.reddit.com/r/gifs/'));
      expect(AdapterRegistry.normalize('pinterest').toString(), equals('https://pinterest.com'));
      expect(AdapterRegistry.normalize('foo.com/x').toString(), equals('https://foo.com/x'));
      expect(AdapterRegistry.normalize('ana.bsky.social').toString(), equals('https://bsky.app/profile/ana.bsky.social'));
      expect(AdapterRegistry.normalize(''), isNull);
    });

    test('detecta YouTube y lo nombra con el título del canal', () async {
      final feed = 'https://www.youtube.com/feeds/videos.xml?channel_id=UC1234567890123456789012';
      final http = FakeHttpGateway({feed: FakeResp.xml(atomYt)});
      final det = await make(http).detect(feed);
      expect(det.found, isTrue);
      expect(det.descriptor!.adapterId, equals('atom_youtube'));
      expect(det.descriptor!.name, equals('Canal Test'));
      expect(det.attempts.first.outcome, equals('OK'));
    });

    test('detecta un blog por autodescubrimiento y una web sin contenido falla limpiamente', () async {
      final http = FakeHttpGateway({
        'https://blog.test/': FakeResp.html('<link rel="alternate" type="application/rss+xml" href="/feed.xml">'),
        'https://blog.test/feed.xml': FakeResp.xml(rssXml),
        'https://vacio.test/': FakeResp.html('<html><body><p>nada</p></body></html>'),
      });
      final reg = make(http);
      final ok = await reg.detect('blog.test');
      expect(ok.descriptor!.adapterId, equals('rss'));
      expect(ok.result!.items, hasLength(4));
      final no = await reg.detect('https://vacio.test/');
      expect(no.found, isFalse);
      expect(no.attempts, isNotEmpty);
    });

    test('registro dinámico y reporte a telemetría', () async {
      final reports = <ConnectorReport>[];
      final sink = _ListSink(reports);
      final http = FakeHttpGateway({'https://blog.test/feed.xml': FakeResp.xml(rssXml)});
      final reg = make(http, sink);
      expect(reg.adapters, hasLength(4));
      expect(reg.unregister('html_comics'), isTrue);
      expect(reg.adapters, hasLength(3));
      await reg.fetch(desc('rss', 'https://blog.test/feed.xml'));
      await reg.fetch(desc('inexistente', 'https://x.test'));
      expect(reports, hasLength(2));
      expect(reports[0].ok, isTrue);
      expect(reports[0].items, equals(4));
      expect(reports[0].httpStatus, equals(200));
      expect(reports[1].error, contains('no registrado'));
    });
  });
}

class _ListSink implements ConnectorLogSink {
  final List<ConnectorReport> list;
  _ListSink(this.list);
  @override
  void report(ConnectorReport r) => list.add(r);
}
