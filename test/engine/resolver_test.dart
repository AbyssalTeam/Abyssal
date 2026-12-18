import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/resolver/embed_rules.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

AbyssalItem link(String url, {ContentFormat f = ContentFormat.textPost, MediaRef? thumb}) => AbyssalItem.create(
    sourceId: 's', adapterId: 'rss', sourceName: 'S', title: 'T', canonicalUrl: url, format: f, fetchedAt: DateTime.utc(2026, 12, 16), thumbnail: thumb);

void main() {
  group('miniaturas', () {
    test('descarta basura y sube la resolución', () {
      expect(MediaResolver.cleanThumbnail('https://x.test/logo.png'), isNull);
      expect(MediaResolver.cleanThumbnail('https://x.test/avatar/u1.jpg'), isNull);
      expect(MediaResolver.cleanThumbnail('data:image/gif;base64,AAAA'), isNull);
      expect(MediaResolver.cleanThumbnail('https://x.test/a.jpg', width: 20, height: 20), isNull);
      expect(MediaResolver.cleanThumbnail('/p/a.jpg', base: Uri.parse('https://x.test/z/'))!.url, equals('https://x.test/p/a.jpg'));
      expect(MediaResolver.upgradeThumbnailUrl('https://i.pinimg.com/236x/ab/cd.jpg'), equals('https://i.pinimg.com/736x/ab/cd.jpg'));
      expect(MediaResolver.upgradeThumbnailUrl('https://blog.test/wp/foto-150x150.jpg'), equals('https://blog.test/wp/foto.jpg'));
      expect(MediaResolver.upgradeThumbnailUrl('https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg'), equals('https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg'));
      expect(MediaResolver.upgradeThumbnailUrl('https://i.imgur.com/AbCdE1t.jpg'), equals('https://i.imgur.com/AbCdE1.jpg'));
    });
    test('pickBest elige la de más área y salta iconos', () {
      final best = MediaResolver.pickBestThumbnail(const [
        MediaRef(url: 'https://x.test/icon.png', width: 512, height: 512),
        MediaRef(url: 'https://x.test/a.jpg', width: 200, height: 100),
        MediaRef(url: 'https://x.test/b.jpg', width: 800, height: 600),
      ]);
      expect(best!.url, equals('https://x.test/b.jpg'));
    });
  });

  group('secuencias de imágenes', () {
    test('mantiene el orden del DOM cuando los nombres no son numéricos', () {
      final imgs = ['zeta', 'alfa', 'mike', 'bravo', 'kilo'].map((n) => '<img src="https://c.test/$n-img.jpg" width="900" height="1300">').join();
      final seq = MediaResolver.extractImageSequence('<div>$imgs</div>', Uri.parse('https://c.test/'));
      expect(seq.map((e) => e.url.split('/').last).toList(), equals(['zeta-img.jpg', 'alfa-img.jpg', 'mike-img.jpg', 'bravo-img.jpg', 'kilo-img.jpg']));
    });
    test('srcset: usa la versión más grande; resuelve rutas relativas; deduplica', () {
      final imgs = List.generate(5, (i) => '<img srcset="/s/$i-s.jpg 300w, /s/$i-l.jpg 1200w" alt="">').join() + '<img src="/s/0-l.jpg">';
      final seq = MediaResolver.extractImageSequence('<main>$imgs</main>', Uri.parse('https://c.test/ch/'));
      expect(seq, hasLength(5));
      expect(seq.first.url, equals('https://c.test/s/0-l.jpg'));
    });
    test('menos de minImages → vacío', () {
      expect(MediaResolver.extractImageSequence('<div><img src="https://c.test/1.jpg"><img src="https://c.test/2.jpg"></div>', Uri.parse('https://c.test/')), isEmpty);
    });
  });

  group('reglas de embed', () {
    test('YouTube, Shorts, TikTok, Vimeo, Dailymotion, Streamable, Pornhub', () {
      expect(EmbedRules.forUrl('https://www.youtube.com/watch?v=dQw4w9WgXcQ')!.provider, equals('youtube'));
      final sh = EmbedRules.forUrl('https://www.youtube.com/shorts/dQw4w9WgXcQ')!;
      expect(sh.vertical, isTrue);
      expect(EmbedRules.forUrl('https://youtu.be/dQw4w9WgXcQ')!.id, equals('dQw4w9WgXcQ'));
      expect(EmbedRules.forUrl('https://www.tiktok.com/@a/video/7123456789')!.id, equals('7123456789'));
      expect(EmbedRules.forUrl('https://vimeo.com/123456789')!.embedUrl, contains('player.vimeo.com/video/123456789'));
      expect(EmbedRules.forUrl('https://www.dailymotion.com/video/x8abc12')!.embedUrl, contains('/embed/video/x8abc12'));
      expect(EmbedRules.forUrl('https://streamable.com/abc123')!.embedUrl, equals('https://streamable.com/e/abc123?autoplay=1'));
      expect(EmbedRules.forUrl('https://www.pornhub.com/view_video.php?viewkey=ph5abc')!.embedUrl, equals('https://www.pornhub.com/embed/ph5abc'));
      expect(EmbedRules.forUrl('https://ejemplo.test/articulo'), isNull);
    });
    test('detecta iframes conocidos dentro de un HTML', () {
      final m = EmbedRules.fromHtml('<p><iframe width="560" src="https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?rel=0"></iframe></p>');
      expect(m!.provider, equals('youtube'));
      expect(EmbedRules.fromHtml('<iframe src="//player.vimeo.com/video/987654321"></iframe>')!.provider, equals('vimeo'));
      expect(EmbedRules.fromHtml('<iframe src="https://ads.test/x"></iframe>'), isNull);
    });
  });

  group('analyzeHtml', () {
    test('og:video directo con dimensiones', () {
      final f = MediaResolver.analyzeHtml(
          '<meta property="og:image" content="/img/c.jpg"><meta property="og:video:url" content="https://v.test/a.mp4"><meta property="og:video:width" content="1080"><meta property="og:video:height" content="1920">',
          Uri.parse('https://v.test/p/1'));
      expect(f.ogImage, equals('https://v.test/img/c.jpg'));
      expect(f.directVideo, equals('https://v.test/a.mp4'));
      expect(f.videoHeight, equals(1920));
    });
    test('<video>, JSON-LD y twitter:player', () {
      expect(MediaResolver.analyzeHtml('<video controls><source src="/m/a.m3u8"></video>', Uri.parse('https://v.test/')).directVideo, equals('https://v.test/m/a.m3u8'));
      expect(MediaResolver.analyzeHtml('<script type="application/ld+json">{"@type":"VideoObject","contentUrl":"https:\\/\\/v.test\\/x.mp4"}</script>', Uri.parse('https://v.test/')).directVideo, equals('https://v.test/x.mp4'));
      expect(MediaResolver.analyzeHtml('<meta name="twitter:player" content="https://v.test/player/9">', Uri.parse('https://v.test/')).playerUrl, equals('https://v.test/player/9'));
    });
  });

  group('enrich', () {
    test('enlace → vídeo directo vertical; marca resuelto y no repite', () async {
      final http = FakeHttpGateway({
        'https://v.test/p/1': FakeResp.html('<meta property="og:image" content="https://v.test/c.jpg"><meta property="og:video" content="https://v.test/a.mp4"><meta property="og:video:width" content="720"><meta property="og:video:height" content="1280">'),
      });
      final r = MediaResolver(http: http);
      final out = await r.enrich(link('https://v.test/p/1'));
      expect(out.format, equals(ContentFormat.video9x16));
      expect(out.video!.kind, equals(MediaKind.video));
      expect(out.thumbnail!.url, equals('https://v.test/c.jpg'));
      expect(out.extra['resolved'], isTrue);
      final again = await r.enrich(out);
      expect(identical(again, out), isTrue);
      expect(http.gets, hasLength(1));
    });
    test('regla de URL no necesita red (Pornhub → embed oficial)', () async {
      final http = FakeHttpGateway();
      final out = await MediaResolver(http: http).enrich(link('https://www.pornhub.com/view_video.php?viewkey=ph5abc'));
      expect(out.video!.provider, equals('pornhub'));
      expect(out.format, equals(ContentFormat.video16x9));
      expect(http.gets, isEmpty);
    });
    test('capítulo sin páginas → las extrae', () async {
      final imgs = List.generate(6, (i) => '<img data-src="https://c.test/c/${i + 1}.jpg" width="800" height="1100">').join();
      final http = FakeHttpGateway({'https://c.test/ch/1': FakeResp.html('<div id="r">$imgs</div>')});
      final out = await MediaResolver(http: http).enrich(link('https://c.test/ch/1', f: ContentFormat.comicChapter));
      expect(out.pages, hasLength(6));
      expect(out.pages.first.url, endsWith('/1.jpg'));
    });
    test('fallo de red no lanza y NO marca resuelto (permite reintentar online)', () async {
      final http = FakeHttpGateway()..failUrls.add('https://x.test/a');
      final out = await MediaResolver(http: http).enrich(link('https://x.test/a'));
      expect(out.extra['resolved'], isNot(true));
      expect(out.video, isNull);
    });
  });

  group('planFor', () {
    final r = MediaResolver(http: FakeHttpGateway());
    AbyssalItem withVideo(MediaRef v, {String url = 'https://s.test/p'}) => link(url).copyWith(format: ContentFormat.video16x9, video: v);
    test('direct / hls con Referer, y archivo local sin cabeceras', () {
      final d = r.planFor(withVideo(const MediaRef(url: 'https://cdn.test/a.mp4', kind: MediaKind.video)));
      expect(d.mode, equals(PlaybackMode.direct));
      expect(d.headers['Referer'], equals('https://s.test/'));
      expect(r.planFor(withVideo(const MediaRef(url: 'https://cdn.test/a.m3u8', kind: MediaKind.hls))).mode, equals(PlaybackMode.hls));
      final local = r.planFor(withVideo(const MediaRef(url: 'https://cdn.test/a.mp4', kind: MediaKind.video, localPath: '/data/a.mp4')));
      expect(local.url, equals('/data/a.mp4'));
      expect(local.headers, isEmpty);
    });
    test('embeds: YouTube con baseUrl propio, TikTok y genérico', () {
      final y = r.planFor(withVideo(const MediaRef(url: 'https://www.youtube.com/embed/dQw4w9WgXcQ', kind: MediaKind.embed, provider: 'youtube', providerId: 'dQw4w9WgXcQ')));
      expect(y.mode, equals(PlaybackMode.embedHtml));
      expect(y.baseUrl, equals('https://www.youtube.com'));
      expect(y.html, contains('youtube.com/embed/dQw4w9WgXcQ'));
      final t = r.planFor(withVideo(const MediaRef(url: 'x', kind: MediaKind.embed, provider: 'tiktok', providerId: '77')));
      expect(t.html, contains('tiktok.com/player/v1/77'));
      final g = r.planFor(withVideo(const MediaRef(url: 'https://player.test/e/1', kind: MediaKind.embed, provider: 'generic'), url: 'https://site.test/v'));
      expect(g.baseUrl, equals('https://site.test'));
      expect(g.html, contains('https://player.test/e/1'));
    });
    test('página y sin vídeo', () {
      expect(r.planFor(withVideo(const MediaRef(url: 'https://s.test/p', kind: MediaKind.page))).mode, equals(PlaybackMode.page));
      expect(r.planFor(link('https://s.test/x')).isPlayable, isFalse);
    });
  });
}
