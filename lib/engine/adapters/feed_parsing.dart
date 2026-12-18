import 'dart:convert';

import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:abyssal/engine/resolver/embed_rules.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';
import 'package:xml/xml.dart' as xml;

/// Utilidades compartidas por los adaptadores de feeds (RSS / Atom / JSON Feed).
class FeedParsing {
  static bool looksFeed(String body) {
    final h = body.trimLeft();
    final head = h.length > 1500 ? h.substring(0, 1500) : h;
    if (head.contains('<rss') || head.contains('<feed') || head.contains('<rdf:RDF')) return true;
    if (h.startsWith('{') && head.contains('jsonfeed.org')) return true;
    return false;
  }

  static const _months = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  /// ISO-8601 (Atom) o RFC-822 (RSS).
  static DateTime? parseDate(String? s) {
    if (s == null) return null;
    final t = s.trim();
    if (t.isEmpty) return null;
    final iso = DateTime.tryParse(t);
    if (iso != null) return iso.toUtc();
    final m = RegExp(r'(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|GMT|UTC|Z)?').firstMatch(t);
    if (m == null) return null;
    final mon = _months[m.group(2)!.toLowerCase()];
    if (mon == null) return null;
    var dt = DateTime.utc(int.parse(m.group(3)!), mon, int.parse(m.group(1)!), int.parse(m.group(4)!), int.parse(m.group(5)!),
        int.tryParse(m.group(6) ?? '0') ?? 0);
    final z = m.group(7);
    if (z != null && (z.startsWith('+') || z.startsWith('-'))) {
      final sign = z.startsWith('-') ? -1 : 1;
      final off = Duration(hours: int.parse(z.substring(1, 3)), minutes: int.parse(z.substring(3, 5)));
      dt = sign > 0 ? dt.subtract(off) : dt.add(off);
    }
    return dt;
  }

  static String childText(xml.XmlElement e, String local) {
    for (final c in e.childElements) {
      if (c.name.local == local) return c.innerText.trim();
    }
    return '';
  }

  static List<String> imagesInHtml(String html, Uri base) {
    final out = <String>[];
    for (final m in RegExp(r'''<img[^>]+(?:data-src|src)=["']([^"']+)["']''', caseSensitive: false).allMatches(html)) {
      final u = absoluteUrl(base, decodeEntities(m.group(1)!));
      if (u.isNotEmpty && !MediaResolver.looksLikeJunkImage(u) && !out.contains(u)) out.add(u);
    }
    return out;
  }

  /// Convierte una entrada RSS/Atom en AbyssalItem.
  static AbyssalItem? entryToItem(xml.XmlElement e, SourceDescriptor s, String adapterId, Uri base, DateTime now) {
    var title = collapseWs(htmlToText(childText(e, 'title')));
    var link = '';
    for (final l in e.childElements.where((x) => x.name.local == 'link')) {
      final href = l.getAttribute('href');
      if (href != null && href.isNotEmpty) {
        final rel = l.getAttribute('rel') ?? 'alternate';
        if (rel == 'alternate' || link.isEmpty) link = href;
      } else if (l.innerText.trim().isNotEmpty) {
        link = l.innerText.trim();
      }
    }
    if (link.isEmpty) {
      final g = childText(e, 'guid');
      if (g.startsWith('http')) link = g;
    }
    if (link.isEmpty) return null;
    link = absoluteUrl(base, link);

    String thumb = '';
    String video = '';
    int? vw, vh;
    for (final m in e.descendantElements) {
      final n = m.name.local;
      if (n == 'thumbnail') {
        if (thumb.isEmpty) thumb = m.getAttribute('url') ?? '';
      } else if (n == 'content' || n == 'enclosure') {
        final u = m.getAttribute('url') ?? '';
        if (u.isEmpty) continue;
        final ty = (m.getAttribute('type') ?? '').toLowerCase();
        final med = (m.getAttribute('medium') ?? '').toLowerCase();
        if (ty.startsWith('video') || med == 'video' || isVideoUrl(u)) {
          if (video.isEmpty) {
            video = u;
            vw = int.tryParse(m.getAttribute('width') ?? '');
            vh = int.tryParse(m.getAttribute('height') ?? '');
          }
        } else if (ty.startsWith('image') || med == 'image' || isImageUrl(u)) {
          if (thumb.isEmpty) thumb = u;
        }
      }
    }
    var html = '';
    for (final k in ['encoded', 'description', 'summary', 'content']) {
      final v = childText(e, k);
      if (v.isNotEmpty) {
        html = v;
        break;
      }
    }
    final inline = html.isEmpty ? <String>[] : imagesInHtml(html, base);
    if (thumb.isEmpty && inline.isNotEmpty) thumb = inline.first;
    final body = html.isEmpty ? '' : collapseWs(htmlToText(html));
    if (title.isEmpty) title = body.isEmpty ? link : clip(body, 140);

    final tags = <String>{
      for (final c in e.childElements.where((x) => x.name.local == 'category'))
        (c.getAttribute('term') ?? c.innerText).trim().toLowerCase()
    }..removeWhere((t) => t.isEmpty);
    var author = childText(e, 'creator');
    if (author.isEmpty) {
      for (final a in e.childElements.where((x) => x.name.local == 'author')) {
        author = childText(a, 'name');
        if (author.isEmpty) author = a.innerText.trim();
      }
    }
    final published = parseDate(childText(e, 'pubDate').isNotEmpty
        ? childText(e, 'pubDate')
        : (childText(e, 'published').isNotEmpty ? childText(e, 'published') : (childText(e, 'updated').isNotEmpty ? childText(e, 'updated') : childText(e, 'date'))));

    final thumbRef = MediaResolver.cleanThumbnail(thumb, base: base);
    AbyssalItem build(ContentFormat f, {MediaRef? vid, List<MediaRef> pages = const [], double? aspect}) => AbyssalItem.create(
          sourceId: s.id,
          adapterId: adapterId,
          sourceName: s.name,
          title: title,
          canonicalUrl: link,
          format: f,
          fetchedAt: now,
          aspectRatio: aspect,
          author: author.isEmpty ? null : author,
          body: body.isEmpty ? null : clip(body, 600),
          thumbnail: thumbRef,
          video: vid,
          pages: pages,
          publishedAt: published,
          tags: tags,
        );

    final rule = EmbedRules.forUrl(link);
    if (rule != null) {
      final it = build(rule.vertical ? ContentFormat.video9x16 : ContentFormat.video16x9);
      return MediaResolver.applyEmbed(it, rule);
    }
    if (video.isNotEmpty) {
      final fmt = ContentFormatX.classifyVideo(width: vw, height: vh);
      final hls = isHlsUrl(video);
      return build(
        fmt,
        vid: MediaRef(url: absoluteUrl(base, video), kind: hls ? MediaKind.hls : MediaKind.video, width: vw, height: vh),
        aspect: (vw != null && vh != null && vh > 0) ? vw / vh : null,
      );
    }
    final pages = <MediaRef>[
      if (thumbRef != null) thumbRef,
      for (final u in inline)
        if (thumbRef == null || u != thumbRef.url) MediaRef(url: MediaResolver.upgradeThumbnailUrl(u)),
    ];
    if (pages.length >= 2 || (pages.length == 1 && body.length < 200)) return build(ContentFormat.gallery, pages: pages);
    return build(ContentFormat.textPost);
  }

  /// Parsea RSS/Atom/RDF o JSON Feed. Devuelve items + título del feed.
  static AdapterResult parse(String body, SourceDescriptor s, String adapterId, Uri base, DateTime now, AdapterContext ctx, {int max = 50}) {
    if (body.trimLeft().startsWith('{')) return _jsonFeed(body, s, adapterId, base, now, ctx, max);
    final xml.XmlDocument doc;
    try {
      doc = xml.XmlDocument.parse(body);
    } catch (e) {
      ctx.parseError('XML inválido: $e');
      return AdapterResult.empty;
    }
    final root = doc.rootElement;
    var ftitle = '';
    for (final c in root.childElements) {
      if (c.name.local == 'title') {
        ftitle = c.innerText.trim();
        break;
      }
      if (c.name.local == 'channel') {
        ftitle = childText(c, 'title');
        break;
      }
    }
    final entries = root.descendantElements.where((e) => e.name.local == 'item' || e.name.local == 'entry').take(max);
    final out = <AbyssalItem>[];
    for (final e in entries) {
      try {
        final it = entryToItem(e, s, adapterId, base, now);
        if (it != null) out.add(it);
      } catch (err) {
        ctx.parseError('entrada ilegible: $err');
      }
    }
    return AdapterResult(out, title: ftitle.isEmpty ? null : collapseWs(ftitle));
  }

  static AdapterResult _jsonFeed(String body, SourceDescriptor s, String adapterId, Uri base, DateTime now, AdapterContext ctx, int max) {
    final dynamic j;
    try {
      j = jsonDecode(body);
    } catch (e) {
      ctx.parseError('JSON Feed inválido: $e');
      return AdapterResult.empty;
    }
    if (j is! Map) return AdapterResult.empty;
    final out = <AbyssalItem>[];
    for (final it in ((j['items'] as List?) ?? const []).take(max)) {
      if (it is! Map) continue;
      final url = (it['url'] ?? it['external_url'] ?? '').toString();
      if (url.isEmpty) continue;
      var img = (it['image'] ?? it['banner_image'] ?? '').toString();
      var video = '';
      for (final a in ((it['attachments'] as List?) ?? const [])) {
        if (a is! Map) continue;
        final ty = (a['mime_type'] ?? '').toString();
        final u = (a['url'] ?? '').toString();
        if (ty.startsWith('video') && video.isEmpty) video = u;
        if (ty.startsWith('image') && img.isEmpty) img = u;
      }
      final text = collapseWs(htmlToText((it['content_html'] ?? it['content_text'] ?? '').toString()));
      var title = collapseWs((it['title'] ?? '').toString());
      if (title.isEmpty) title = text.isEmpty ? url : clip(text, 140);
      final thumb = MediaResolver.cleanThumbnail(img, base: base);
      final fmt = video.isNotEmpty ? ContentFormat.video16x9 : (thumb != null ? ContentFormat.gallery : ContentFormat.textPost);
      out.add(AbyssalItem.create(
        sourceId: s.id,
        adapterId: adapterId,
        sourceName: s.name,
        title: title,
        canonicalUrl: url,
        format: fmt,
        fetchedAt: now,
        body: text.isEmpty ? null : clip(text, 600),
        thumbnail: thumb,
        video: video.isEmpty ? null : MediaRef(url: video, kind: isHlsUrl(video) ? MediaKind.hls : MediaKind.video),
        pages: (fmt == ContentFormat.gallery && thumb != null) ? [thumb] : const [],
        publishedAt: parseDate((it['date_published'] ?? '').toString()),
      ));
    }
    final t = (j['title'] ?? '').toString();
    return AdapterResult(out, title: t.isEmpty ? null : t);
  }
}
