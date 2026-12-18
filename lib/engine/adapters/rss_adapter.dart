import 'package:abyssal/engine/adapters/feed_parsing.dart';
import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:html/parser.dart' as html_parser;

/// Conector RSS 2.0 / Atom / RDF / JSON Feed genérico, con autodescubrimiento de feeds en cualquier web.
class RssAdapter extends SourceAdapter {
  const RssAdapter();
  @override
  String get id => 'rss';
  @override
  String get displayName => 'RSS / Atom / JSON Feed';

  @override
  double match(Uri url) {
    final s = url.toString().toLowerCase();
    if (s.contains('feeds/videos.xml')) return 0.1; // lo atiende atom_youtube
    if (RegExp(r'\.(rss|xml|atom)(\?|$)').hasMatch(s) || url.path.contains('/feed') || url.path.contains('/rss')) return 0.8;
    return 0.3; // cualquier web: autodescubrimiento
  }

  /// Rutas de feed conocidas por sitio.
  List<Uri> _siteGuesses(Uri u) {
    final h = u.host.toLowerCase();
    final seg = u.pathSegments.where((x) => x.isNotEmpty).toList();
    if (h.contains('pinterest.')) {
      if (seg.length == 1) return [Uri.parse('https://www.pinterest.com/${seg[0]}/feed.rss')];
      if (seg.length >= 2) return [Uri.parse('https://www.pinterest.com/${seg[0]}/${seg[1]}.rss')];
    }
    if (h.endsWith('tumblr.com')) return [Uri.parse('https://${u.host}/rss')];
    return const [];
  }

  @override
  Future<SourceDescriptor?> configure(Uri url, String sourceId, AdapterContext ctx) async {
    SourceDescriptor make(Uri endpoint) =>
        SourceDescriptor(id: sourceId, adapterId: id, url: url.toString(), endpoint: endpoint.toString(), name: url.host);

    for (final g in _siteGuesses(url)) {
      final r = await ctx.get(g, tag: 'RSS');
      if (r != null && r.ok && FeedParsing.looksFeed(r.text)) return make(g);
    }
    final r = await ctx.get(url, tag: 'RSS');
    if (r == null || !r.ok) return null;
    final body = r.text;
    if (FeedParsing.looksFeed(body)) return make(url);

    // <link rel="alternate" type="application/rss+xml">
    final doc = html_parser.parse(body);
    final found = <String>[];
    for (final l in doc.querySelectorAll('link[href]')) {
      final rel = (l.attributes['rel'] ?? '').toLowerCase();
      final type = (l.attributes['type'] ?? '').toLowerCase();
      if (!rel.contains('alternate') || type.contains('oembed')) continue;
      if (type.contains('rss') || type.contains('atom') || type.contains('feed+json') || type == 'application/xml' || type == 'text/xml') {
        final u = absoluteUrl(r.url, l.attributes['href'] ?? '');
        if (u.isNotEmpty && !found.contains(u)) found.add(u);
      }
    }
    found.sort((a, b) => (a.toLowerCase().contains('comment') ? 1 : 0).compareTo(b.toLowerCase().contains('comment') ? 1 : 0));
    ctx.note('autodescubrimiento: ${found.length} feed(s)');
    for (final f in found.take(3)) {
      final fr = await ctx.get(Uri.parse(f), tag: 'RSS');
      if (fr != null && fr.ok && FeedParsing.looksFeed(fr.text)) return make(Uri.parse(f));
    }

    // Rutas comunes
    final origin = '${url.scheme}://${url.host}${url.hasPort ? ':${url.port}' : ''}';
    final trimmed = url.toString().replaceAll(RegExp(r'/+$'), '');
    final probes = <String>{'$trimmed/feed', '$origin/feed', '$origin/rss', '$origin/atom.xml', '$origin/feed.xml', '$origin/index.xml'}.take(6);
    for (final p in probes) {
      final pr = await ctx.get(Uri.parse(p), tag: 'RSS');
      if (pr != null && pr.ok && FeedParsing.looksFeed(pr.text)) return make(Uri.parse(p));
    }
    return null;
  }

  @override
  Future<AdapterResult> fetch(SourceDescriptor source, AdapterContext ctx) async {
    final endpoint = Uri.parse(source.endpoint);
    final r = await ctx.get(endpoint, tag: 'RSS');
    if (r == null || !r.ok) return AdapterResult.empty;
    return FeedParsing.parse(r.text, source, id, endpoint, ctx.clock.now(), ctx);
  }
}
