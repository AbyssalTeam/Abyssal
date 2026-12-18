import 'package:abyssal/engine/core/diagnostics.dart';
import 'package:abyssal/engine/core/http_gateway.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/resolver/embed_rules.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

enum PlaybackMode { none, direct, hls, embedHtml, page }

/// Instrucciones MÍNIMAS para reproducir un item en sitio. La UI solo ejecuta el plan:
/// direct/hls → reproductor nativo con `url` + `headers`; embedHtml → WebView.loadHtmlString(html, baseUrl);
/// page → WebView.loadRequest(url).
class PlaybackPlan {
  final PlaybackMode mode;
  final String url;
  final Map<String, String> headers;
  final String? html;
  final String? baseUrl;
  final double aspect;
  final String reason;
  const PlaybackPlan(this.mode, this.url, {this.headers = const {}, this.html, this.baseUrl, this.aspect = 16 / 9, this.reason = ''});
  static const none = PlaybackPlan(PlaybackMode.none, '');
  bool get isPlayable => mode != PlaybackMode.none;
}

/// Datos extraídos del HTML de una página (sin red).
class PageFacts {
  final String? ogImage;
  final String? directVideo;
  final EmbedMatch? embed;
  final String? playerUrl;
  final String? ogType;
  final int? videoWidth;
  final int? videoHeight;
  final bool hasVideoTag;
  const PageFacts({this.ogImage, this.directVideo, this.embed, this.playerUrl, this.ogType, this.videoWidth, this.videoHeight, this.hasVideoTag = false});
}

class _Img {
  final dom.Element el;
  final String url;
  final int? w;
  final int? h;
  _Img(this.el, this.url, this.w, this.h);
}

/// Resolución de medios: miniaturas limpias, secuencias ordenadas de imágenes y planes de reproducción.
class MediaResolver {
  final HttpGateway http;
  final EngineLogger log;
  final Duration timeout;
  MediaResolver({required this.http, this.log = const NullLogger(), this.timeout = const Duration(seconds: 8)});

  // ───────────────────────── Miniaturas ─────────────────────────
  static final _junk = RegExp(
      r'(sprite|/icons?[/_.-]|[/_.-]icon[/_.-]|logo|avatar|emoji|favicon|pixel|spacer|blank|placeholder|loading|gravatar|badge|doubleclick|tracking|/ads?/|1x1|\.svg(\?|$)|\.gif\?.*ad)',
      caseSensitive: false);

  static bool looksLikeJunkImage(String url) => _junk.hasMatch(url);

  /// Sube la resolución de miniaturas con patrones de tamaño conocidos.
  static String upgradeThumbnailUrl(String url) {
    var u = url;
    u = u.replaceAllMapped(RegExp(r'/(?:60x60|75x75|136x136|170x|236x|474x)/'), (_) => '/736x/'); // Pinterest
    u = u.replaceFirstMapped(RegExp(r'-\d{2,4}x\d{2,4}(\.(?:jpe?g|png|webp))(\?.*)?$', caseSensitive: false), (m) => m.group(1)!); // WordPress
    u = u.replaceFirstMapped(RegExp(r'(i\.ytimg\.com/vi/[A-Za-z0-9_-]{11})/(?:default|mqdefault|sddefault)\.jpg'), (m) => '${m.group(1)}/hqdefault.jpg');
    u = u.replaceFirstMapped(RegExp(r'(i\.imgur\.com/[A-Za-z0-9]{5,8})[sbtmlh](\.(?:jpe?g|png))'), (m) => '${m.group(1)}${m.group(2)}');
    return u;
  }

  /// Limpia una URL candidata: absoluta, sin basura, mejor resolución. Null si es un icono/anuncio.
  static MediaRef? cleanThumbnail(String? raw, {Uri? base, int? width, int? height}) {
    if (raw == null) return null;
    var u = raw.trim();
    if (u.isEmpty || u.startsWith('data:')) return null;
    if (base != null) u = absoluteUrl(base, u);
    if (!u.startsWith('http')) return null;
    if (looksLikeJunkImage(u)) return null;
    if ((width != null && width < 64) || (height != null && height < 64)) return null;
    return MediaRef(url: upgradeThumbnailUrl(u), kind: MediaKind.image, width: width, height: height);
  }

  /// Elige la mejor entre varias candidatas (la de más área; sin datos de tamaño, la primera limpia).
  static MediaRef? pickBestThumbnail(Iterable<MediaRef> candidates) {
    MediaRef? best;
    var bestArea = -1;
    for (final c in candidates) {
      final cleaned = cleanThumbnail(c.url, width: c.width, height: c.height);
      if (cleaned == null) continue;
      final a = (c.width ?? 0) * (c.height ?? 0);
      if (best == null || a > bestArea) {
        best = cleaned;
        bestArea = a;
      }
    }
    return best;
  }

  // ───────────────────────── Secuencias de imágenes ─────────────────────────
  static String _largestFromSrcset(String s) {
    var best = '';
    var bw = -1.0;
    for (final part in s.split(',')) {
      final t = part.trim().split(RegExp(r'\s+'));
      if (t.isEmpty || t[0].isEmpty) continue;
      var w = 0.0;
      if (t.length > 1) {
        final n = double.tryParse(t[1].replaceAll(RegExp(r'[wx]'), ''));
        if (n != null) w = t[1].endsWith('x') ? n * 1000 : n;
      }
      if (w > bw) {
        bw = w;
        best = t[0];
      }
    }
    return best;
  }

  static String imgSrc(dom.Element img) {
    for (final k in ['data-src', 'data-lazy-src', 'data-original', 'data-url', 'data-lazy', 'data-srcset', 'srcset', 'src']) {
      var v = (img.attributes[k] ?? '').trim();
      if (v.isEmpty) continue;
      if (k.contains('srcset')) v = _largestFromSrcset(v);
      if (v.isEmpty || v.startsWith('data:')) continue;
      return v;
    }
    return '';
  }

  static int? _numKey(String url) {
    final path = Uri.tryParse(url)?.path ?? url;
    final file = path.split('/').last.replaceFirst(RegExp(r'\.[A-Za-z0-9]+$'), '');
    final m = RegExp(r'(\d+)(?!.*\d)').firstMatch(file);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  static int _depth(dom.Element e) {
    var d = 0;
    dom.Element? c = e;
    while (c != null) {
      c = _parent(c);
      d++;
    }
    return d;
  }

  static dom.Element? _parent(dom.Node n) {
    final p = n.parent;
    return p is dom.Element ? p : null;
  }

  /// Secuencia ORDENADA de imágenes de contenido (capítulo de cómic / galería) dentro de un HTML.
  /// 1) recoge imágenes (lazy-load incluido) y descarta iconos/anuncios; 2) elige el contenedor que
  /// más imágenes agrupa; 3) respeta el orden del DOM salvo que los nombres traigan una numeración clara.
  static List<MediaRef> extractImageSequence(String html, Uri base, {int minImages = 4}) {
    final doc = html_parser.parse(html);
    final cands = <_Img>[];
    for (final el in doc.querySelectorAll('img')) {
      final src = imgSrc(el);
      if (src.isEmpty) continue;
      final url = absoluteUrl(base, src);
      if (url.isEmpty || looksLikeJunkImage(url)) continue;
      final w = int.tryParse((el.attributes['width'] ?? '').replaceAll(RegExp(r'[^0-9]'), ''));
      final h = int.tryParse((el.attributes['height'] ?? '').replaceAll(RegExp(r'[^0-9]'), ''));
      if ((w != null && w < 120) || (h != null && h < 120)) continue;
      cands.add(_Img(el, url, w, h));
    }
    if (cands.length < minImages) return const [];

    final counts = <dom.Element, int>{};
    for (final c in cands) {
      var cur = _parent(c.el);
      var depth = 0;
      while (cur != null && depth < 6) {
        counts[cur] = (counts[cur] ?? 0) + 1;
        cur = _parent(cur);
        depth++;
      }
    }
    // Contenedor: el MÁS PROFUNDO que concentre al menos el 75% de las imágenes del ancestro más poblado.
    // (Evita que un <body> con anuncios/relacionados gane a <div class="reader"> que tiene solo las páginas.)
    var maxCount = 0;
    counts.forEach((_, n) {
      if (n > maxCount) maxCount = n;
    });
    final threshold = (maxCount * 0.75).ceil();
    dom.Element? best;
    var bestCount = 0;
    var bestDepth = -1;
    counts.forEach((el, n) {
      if (n < threshold) return;
      final d = _depth(el);
      if (d > bestDepth || (d == bestDepth && n > bestCount)) {
        best = el;
        bestCount = n;
        bestDepth = d;
      }
    });
    if (best == null || bestCount < minImages) return const [];

    bool inside(dom.Element el) {
      dom.Element? cur = el;
      while (cur != null) {
        if (identical(cur, best)) return true;
        cur = _parent(cur);
      }
      return false;
    }

    final seen = <String>{};
    final picked = <_Img>[];
    for (final c in cands) {
      if (inside(c.el) && seen.add(c.url)) picked.add(c);
    }
    if (picked.length < minImages) return const [];

    final keys = picked.map((p) => _numKey(p.url)).toList();
    if (!keys.contains(null) && keys.toSet().length == keys.length) {
      final idx = List<int>.generate(picked.length, (i) => i)..sort((a, b) => keys[a]!.compareTo(keys[b]!));
      return [for (final i in idx) MediaRef(url: picked[i].url, width: picked[i].w, height: picked[i].h)];
    }
    return [for (final p in picked) MediaRef(url: p.url, width: p.w, height: p.h)];
  }

  Future<List<MediaRef>> resolveChapterPages(Uri chapterUrl, {int minImages = 4}) async {
    try {
      final r = await http.get(chapterUrl, timeout: timeout);
      if (!r.ok || !r.contentType.contains('html')) {
        log.log(LogLevel.warn, 'RESOLVE', 'capítulo $chapterUrl → HTTP ${r.status}');
        return const [];
      }
      final pages = extractImageSequence(r.text, r.url, minImages: minImages);
      log.log(LogLevel.info, 'RESOLVE', 'capítulo $chapterUrl → ${pages.length} páginas');
      return pages;
    } on HttpFailure catch (e) {
      log.log(LogLevel.warn, 'RESOLVE', 'capítulo $chapterUrl ✗ ${e.message}');
      return const [];
    }
  }

  // ───────────────────────── Análisis de página ─────────────────────────
  static String metaTag(String body, List<String> keys) {
    for (final k in keys) {
      final key = RegExp.escape(k);
      final a = RegExp('<meta[^>]+(?:property|name)=["\']$key["\'][^>]*content=["\']([^"\']*)["\']', caseSensitive: false).firstMatch(body);
      if (a != null && a.group(1)!.trim().isNotEmpty) return decodeEntities(a.group(1)!.trim());
      final b = RegExp('<meta[^>]+content=["\']([^"\']*)["\'][^>]*(?:property|name)=["\']$key["\']', caseSensitive: false).firstMatch(body);
      if (b != null && b.group(1)!.trim().isNotEmpty) return decodeEntities(b.group(1)!.trim());
    }
    return '';
  }

  /// Extrae de un HTML: miniatura, vídeo directo, embed conocido, reproductor declarado…
  static PageFacts analyzeHtml(String html, Uri base) {
    final head = html.length > 400000 ? html.substring(0, 400000) : html;
    final og = absoluteUrl(base, metaTag(head, ['og:image', 'og:image:url', 'twitter:image']));

    String? direct;
    for (final k in ['og:video:secure_url', 'og:video:url', 'og:video', 'twitter:player:stream']) {
      final v = absoluteUrl(base, metaTag(head, [k]));
      if (v.isNotEmpty && isVideoUrl(v)) {
        direct = v;
        break;
      }
    }
    if (direct == null) {
      final vm = RegExp(r'''<(?:video|source)[^>]+src=["']([^"']+\.(?:mp4|m3u8|webm)[^"']*)["']''', caseSensitive: false).firstMatch(head);
      if (vm != null) direct = absoluteUrl(base, decodeEntities(vm.group(1)!));
    }
    if (direct == null) {
      final cm = RegExp(r'"contentUrl"\s*:\s*"([^"]+)"').firstMatch(head);
      if (cm != null) {
        final v = absoluteUrl(base, cm.group(1)!.replaceAll(r'\/', '/'));
        if (isVideoUrl(v)) direct = v;
      }
    }
    final embed = EmbedRules.fromHtml(head);

    var player = absoluteUrl(base, metaTag(head, ['twitter:player', 'og:video:secure_url', 'og:video:url', 'og:video']));
    if (player.isEmpty) {
      final em = RegExp(r'"embedUrl"\s*:\s*"([^"]+)"').firstMatch(head);
      if (em != null) player = absoluteUrl(base, em.group(1)!.replaceAll(r'\/', '/'));
    }
    final vw = int.tryParse(metaTag(head, ['og:video:width', 'twitter:player:width']));
    final vh = int.tryParse(metaTag(head, ['og:video:height', 'twitter:player:height']));
    return PageFacts(
      ogImage: og.isEmpty ? null : og,
      directVideo: direct,
      embed: embed,
      playerUrl: (player.startsWith('http') && !isVideoUrl(player)) ? player : null,
      ogType: metaTag(head, ['og:type']).toLowerCase(),
      videoWidth: vw,
      videoHeight: vh,
      hasVideoTag: head.contains('<video'),
    );
  }

  // ───────────────────────── Enriquecimiento ─────────────────────────
  static bool needsEnrich(AbyssalItem it) {
    if (it.extra['resolved'] == true) return false;
    if (!it.canonicalUrl.startsWith('http')) return false;
    if (isImageUrl(it.canonicalUrl) || isVideoUrl(it.canonicalUrl)) return false;
    if (it.video != null) return false;
    return it.format == ContentFormat.textPost ||
        (it.format == ContentFormat.gallery && it.pages.length <= 1) ||
        (it.format == ContentFormat.comicChapter && it.pages.isEmpty);
  }

  static AbyssalItem applyEmbed(AbyssalItem it, EmbedMatch m) {
    final thumb = it.thumbnail ??
        (m.provider == 'youtube' ? MediaRef(url: 'https://i.ytimg.com/vi/${m.id}/hqdefault.jpg') : null);
    final fmt = m.vertical ? ContentFormat.video9x16 : ContentFormat.video16x9;
    return it.copyWith(
      format: fmt,
      aspectRatio: fmt.defaultAspect,
      thumbnail: thumb,
      video: MediaRef(url: m.embedUrl, kind: MediaKind.embed, provider: m.provider, providerId: m.id),
      extra: {...it.extra, 'resolved': true},
    );
  }

  /// Completa un item: vídeo/embed detrás de un enlace, miniatura, páginas de capítulo.
  Future<AbyssalItem> enrich(AbyssalItem item) async {
    if (!needsEnrich(item)) return item;
    final rule = EmbedRules.forUrl(item.canonicalUrl);
    if (rule != null) return applyEmbed(item, rule);

    final base = Uri.tryParse(item.canonicalUrl);
    if (base == null) return item;
    HttpResponse r;
    try {
      r = await http.get(base, timeout: timeout);
    } on HttpFailure catch (e) {
      log.log(LogLevel.warn, 'RESOLVE', '${item.canonicalUrl} ✗ ${e.message}');
      return item.copyWith(extra: {...item.extra, 'resolved': true});
    }
    if (!r.ok || !r.contentType.contains('html')) {
      return item.copyWith(extra: {...item.extra, 'resolved': true});
    }
    final body = r.text;

    if (item.format == ContentFormat.comicChapter) {
      final pages = extractImageSequence(body, r.url);
      final facts = analyzeHtml(body, r.url);
      return item.copyWith(
        pages: pages.isEmpty ? null : pages,
        thumbnail: item.thumbnail ?? cleanThumbnail(facts.ogImage),
        extra: {...item.extra, 'resolved': true},
      );
    }

    final f = analyzeHtml(body, r.url);
    var out = item.copyWith(
      thumbnail: item.thumbnail ?? cleanThumbnail(f.ogImage),
      extra: {...item.extra, 'resolved': true},
    );
    if (f.directVideo != null) {
      final hls = isHlsUrl(f.directVideo!);
      final fmt = ContentFormatX.classifyVideo(width: f.videoWidth, height: f.videoHeight);
      return out.copyWith(
        format: fmt,
        aspectRatio: (f.videoWidth != null && f.videoHeight != null && f.videoHeight! > 0) ? f.videoWidth! / f.videoHeight! : fmt.defaultAspect,
        video: MediaRef(url: f.directVideo!, kind: hls ? MediaKind.hls : MediaKind.video, width: f.videoWidth, height: f.videoHeight),
      );
    }
    if (f.embed != null) return applyEmbed(out, f.embed!);
    if (f.playerUrl != null) {
      return out.copyWith(
        format: ContentFormat.video16x9,
        video: MediaRef(url: f.playerUrl!, kind: MediaKind.embed, provider: 'generic'),
      );
    }
    final hint = RegExp(r'(view_video|/watch|/videos?/|/v/|/clip|/reel|/embed/)', caseSensitive: false).hasMatch(item.canonicalUrl);
    if ((f.ogType ?? '').startsWith('video') || (hint && f.hasVideoTag)) {
      return out.copyWith(
        format: ContentFormat.video16x9,
        video: MediaRef(url: item.canonicalUrl, kind: MediaKind.page),
      );
    }
    if (out.thumbnail != null && out.format == ContentFormat.textPost && (out.body ?? '').length < 200) {
      out = out.copyWith(format: ContentFormat.gallery, pages: [out.thumbnail!]);
    }
    return out;
  }

  // ───────────────────────── Reproducción en sitio ─────────────────────────
  static String iframeHtml(String src) =>
      '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">'
      '<meta name="referrer" content="strict-origin-when-cross-origin">'
      '<style>html,body{margin:0;height:100%;background:#000;overflow:hidden}'
      'iframe{position:absolute;top:0;left:0;width:100%;height:100%;border:0}</style></head><body>'
      '<iframe src="$src" referrerpolicy="strict-origin-when-cross-origin" '
      'allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>';

  static String _origin(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return 'https://www.google.com';
    return '${u.scheme}://${u.host}';
  }

  /// Plan de reproducción mínimo para un item (síncrono, sin red).
  PlaybackPlan planFor(AbyssalItem item) {
    final v = item.video;
    if (v == null) return PlaybackPlan.none;
    final referer = {'Referer': '${_origin(item.canonicalUrl)}/'};
    switch (v.kind) {
      case MediaKind.video:
        return PlaybackPlan(PlaybackMode.direct, v.localPath ?? v.url,
            headers: v.localPath != null ? const {} : referer, aspect: item.aspectRatio, reason: 'archivo directo');
      case MediaKind.hls:
        return PlaybackPlan(PlaybackMode.hls, v.url, headers: referer, aspect: item.aspectRatio, reason: 'HLS');
      case MediaKind.embed:
        final id = v.providerId ?? '';
        switch (v.provider) {
          case 'youtube':
            return PlaybackPlan(
              PlaybackMode.embedHtml,
              v.url,
              html: iframeHtml('https://www.youtube.com/embed/$id?autoplay=1&playsinline=1&rel=0&loop=1&playlist=$id&modestbranding=1'),
              baseUrl: 'https://www.youtube.com',
              aspect: item.aspectRatio,
              reason: 'YouTube (baseUrl evita el error 153)',
            );
          case 'tiktok':
            return PlaybackPlan(
              PlaybackMode.embedHtml,
              v.url,
              html: iframeHtml('https://www.tiktok.com/player/v1/$id?autoplay=1&loop=1&description=1&music_info=1'),
              baseUrl: 'https://www.tiktok.com',
              aspect: item.aspectRatio,
              reason: 'TikTok player v1',
            );
          default:
            return PlaybackPlan(
              PlaybackMode.embedHtml,
              v.url,
              html: iframeHtml(v.url),
              baseUrl: _origin(item.canonicalUrl),
              aspect: item.aspectRatio,
              reason: 'iframe ${v.provider ?? 'genérico'}',
            );
        }
      case MediaKind.page:
        return PlaybackPlan(PlaybackMode.page, v.url, aspect: item.aspectRatio, reason: 'página con reproductor propio');
      case MediaKind.image:
        return PlaybackPlan.none;
    }
  }
}
