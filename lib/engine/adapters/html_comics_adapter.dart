import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

class _Card {
  final String url;
  final String title;
  final String img;
  _Card(this.url, this.title, this.img);
}

/// Conector HTML para sitios de cómics/manga/galerías sin feed:
///  1) página de CAPÍTULO  → un item `comicChapter` con las páginas ya ordenadas;
///  2) página de SERIE      → un `comicChapter` por capítulo (las páginas se resuelven al verlo);
///  3) rejilla de tarjetas  → items `gallery`/`textPost` (heurística con puerta de calidad).
class HtmlComicsAdapter extends SourceAdapter {
  const HtmlComicsAdapter();
  @override
  String get id => 'html_comics';
  @override
  String get displayName => 'HTML / Cómics';

  static final _chapterRe = RegExp(r'(?:chapter|chap|capitulo|capítulo|cap|ch|episode|episodio|ep)[\s._/-]*(\d+(?:\.\d+)?)', caseSensitive: false);

  @override
  double match(Uri url) {
    final s = url.toString().toLowerCase();
    if (RegExp(r'(manga|manhwa|manhua|comic|webtoon|chapter|capitulo|scan|toon)').hasMatch(s)) return 0.65;
    return 0.15;
  }

  @override
  Future<AdapterResult> fetch(SourceDescriptor source, AdapterContext ctx) async {
    final url = Uri.parse(source.endpoint);
    final r = await ctx.get(url, tag: 'HTML');
    if (r == null || !r.ok || !r.contentType.contains('html')) return AdapterResult.empty;
    final now = ctx.clock.now();
    final body = r.text;
    final doc = html_parser.parse(body);
    final facts = MediaResolver.analyzeHtml(body, r.url);
    final seriesTitle = collapseWs(decodeEntities(MediaResolver.metaTag(body, ['og:title', 'twitter:title']).isNotEmpty
        ? MediaResolver.metaTag(body, ['og:title', 'twitter:title'])
        : (doc.querySelector('title')?.text ?? '')));
    final cover = MediaResolver.cleanThumbnail(facts.ogImage);

    final pages = MediaResolver.extractImageSequence(body, r.url, minImages: 6);
    final chapters = _chapterLinks(doc, r.url);
    ctx.note('páginas=${pages.length} capítulos=${chapters.length}');

    // 1) capítulo
    if (pages.length >= 8 || (pages.length >= 6 && chapters.length < 3)) {
      return AdapterResult([
        AbyssalItem.create(
          sourceId: source.id, adapterId: id, sourceName: source.name,
          title: seriesTitle.isEmpty ? url.host : seriesTitle, canonicalUrl: r.url.toString(),
          format: ContentFormat.comicChapter, fetchedAt: now, aspectRatio: pages.first.aspect,
          thumbnail: cover ?? pages.first, pages: pages,
          extra: {'resolved': true, 'pageCount': pages.length},
        )
      ], title: seriesTitle.isEmpty ? null : seriesTitle);
    }
    // 2) serie con capítulos
    if (chapters.length >= 3) {
      final items = <AbyssalItem>[];
      for (final c in chapters.take(60)) {
        items.add(AbyssalItem.create(
          sourceId: source.id, adapterId: id, sourceName: source.name,
          title: c.title.isEmpty ? '${seriesTitle.isEmpty ? url.host : seriesTitle} · cap. ${c.number}' : c.title,
          canonicalUrl: c.url, format: ContentFormat.comicChapter, fetchedAt: now, thumbnail: cover,
          extra: {'chapter': c.number, 'series': seriesTitle},
        ));
      }
      return AdapterResult(items, title: seriesTitle.isEmpty ? null : seriesTitle);
    }
    // 3) rejilla de tarjetas
    final cards = _cards(doc, r.url);
    ctx.note('tarjetas aceptadas: ${cards.length}');
    return AdapterResult([
      for (final c in cards)
        AbyssalItem.create(
          sourceId: source.id, adapterId: id, sourceName: source.name, title: c.title, canonicalUrl: c.url,
          format: c.img.isNotEmpty ? ContentFormat.gallery : ContentFormat.textPost, fetchedAt: now,
          thumbnail: MediaResolver.cleanThumbnail(c.img), pages: c.img.isNotEmpty && MediaResolver.cleanThumbnail(c.img) != null ? [MediaResolver.cleanThumbnail(c.img)!] : const [],
        )
    ]);
  }

  List<({String url, String title, double number})> _chapterLinks(dom.Document doc, Uri base) {
    final seen = <String>{};
    final out = <({String url, String title, double number})>[];
    for (final a in doc.querySelectorAll('a[href]')) {
      final href = (a.attributes['href'] ?? '').trim();
      if (href.isEmpty || href.startsWith('#') || href.startsWith('javascript:')) continue;
      final text = collapseWs(a.text);
      final m = _chapterRe.firstMatch(href) ?? _chapterRe.firstMatch(text);
      if (m == null) continue;
      final u = absoluteUrl(base, href);
      if (u.isEmpty || !seen.add(u)) continue;
      out.add((url: u, title: text.length > 90 ? text.substring(0, 90) : text, number: double.tryParse(m.group(1)!) ?? 0));
    }
    out.sort((a, b) => b.number.compareTo(a.number)); // el último capítulo primero
    return out;
  }

  static dom.Element? _par(dom.Node n) {
    final p = n.parent;
    return p is dom.Element ? p : null;
  }

  List<_Card> _cards(dom.Document doc, Uri base) {
    final groups = <String, List<_Card>>{};
    var visited = 0;
    for (final a in doc.querySelectorAll('a[href]')) {
      if (++visited > 1500) break;
      final href = (a.attributes['href'] ?? '').trim();
      if (href.isEmpty || href.startsWith('#') || href.startsWith('javascript:') || href.startsWith('mailto:') || href.startsWith('tel:')) continue;
      dom.Element card = a;
      var cur = _par(a);
      var depth = 0;
      while (cur != null && depth < 6 && cur.localName != 'body' && cur.localName != 'html') {
        final hrefs = cur.querySelectorAll('a[href]').map((x) => x.attributes['href'] ?? '').toSet();
        if (hrefs.length > 1) break;
        card = cur;
        cur = _par(cur);
        depth++;
      }
      var title = '';
      final h = card.querySelector('h1, h2, h3, h4, h5');
      if (h != null) title = collapseWs(h.text);
      if (title.length < 6) title = collapseWs(a.text);
      final imgEl = card.querySelector('img');
      if (title.length < 6) title = collapseWs(a.attributes['title'] ?? imgEl?.attributes['alt'] ?? '');
      final src = imgEl == null ? '' : MediaResolver.imgSrc(imgEl);
      if (title.length < 8 && src.isEmpty) continue;
      final u = absoluteUrl(base, href);
      if (u.isEmpty || u == base.toString()) continue;
      final sig = '${card.localName}|${card.attributes['class'] ?? ''}';
      groups.putIfAbsent(sig, () => []).add(_Card(u, title.isEmpty ? u : title, absoluteUrl(base, src)));
    }
    String? bestSig;
    var bestScore = 0.0;
    groups.forEach((sig, list) {
      final distinct = list.map((c) => c.url).toSet().length;
      final imgs = list.where((c) => c.img.isNotEmpty).length;
      final score = distinct + imgs * 0.5;
      if (distinct >= 3 && score > bestScore) {
        bestScore = score;
        bestSig = sig;
      }
    });
    if (bestSig == null) return const [];
    final byUrl = <String, _Card>{};
    for (final c in groups[bestSig]!) {
      byUrl.putIfAbsent(c.url, () => c);
    }
    final uniq = byUrl.values.toList();
    final imgRatio = uniq.where((c) => c.img.isNotEmpty).length / uniq.length;
    final avgLen = uniq.map((c) => c.title.length).fold<int>(0, (a, b) => a + b) / uniq.length;
    final hasClass = bestSig!.split('|').last.trim().isNotEmpty;
    // Puerta de calidad: descarta enlaces de navegación/pie de página.
    final good = imgRatio >= 0.4 || (hasClass && avgLen >= 22 && uniq.length >= 5);
    return good ? uniq.take(60).toList() : const [];
  }
}
