import 'dart:convert';

import 'package:abyssal/engine/adapters/feed_parsing.dart';
import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:abyssal/engine/resolver/embed_rules.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';
import 'package:xml/xml.dart' as xml;

/// Conector Atom de YouTube: canales (@handle, /channel, /c, /user), listas y vídeos sueltos.
/// Los Shorts salen como video9x16; el resto como video16x9. Reproducción por embed oficial.
class AtomYoutubeAdapter extends SourceAdapter {
  const AtomYoutubeAdapter();
  @override
  String get id => 'atom_youtube';
  @override
  String get displayName => 'YouTube (Atom)';

  @override
  double match(Uri url) => (isYoutubeHost(url.toString()) || url.toString().contains('feeds/videos.xml')) ? 0.95 : 0;

  Future<String?> _channelId(Uri url, AdapterContext ctx) async {
    final r = await ctx.get(url, tag: 'YT', headers: {'Cookie': 'CONSENT=YES+1; SOCS=CAI', 'Accept-Language': 'en-US,en;q=0.9'});
    if (r == null || !r.ok) return null;
    final t = r.text;
    for (final re in [
      RegExp(r'feeds/videos\.xml\?channel_id=(UC[\w-]{22})'),
      RegExp(r'"channelId":"(UC[\w-]{22})"'),
      RegExp(r'"externalId":"(UC[\w-]{22})"'),
      RegExp(r'channel/(UC[\w-]{22})'),
    ]) {
      final m = re.firstMatch(t);
      if (m != null) return m.group(1);
    }
    return null;
  }

  @override
  Future<SourceDescriptor?> configure(Uri url, String sourceId, AdapterContext ctx) async {
    SourceDescriptor make(String endpoint, {Map<String, dynamic> params = const {}, String? name}) => SourceDescriptor(
        id: sourceId, adapterId: id, url: url.toString(), endpoint: endpoint, name: name ?? 'YouTube', params: params);

    if (url.toString().contains('feeds/videos.xml')) return make(url.toString());
    final vid = youtubeId(url.toString());
    final p = url.path;
    final isVideoPath = url.host.contains('youtu.be') || p.startsWith('/watch') || p.startsWith('/shorts') || p.startsWith('/embed') || p.startsWith('/live');
    if (vid != null && isVideoPath) {
      return make(url.toString(), params: {'video': vid, 'short': p.startsWith('/shorts')}, name: 'YouTube $vid');
    }
    final list = url.queryParameters['list'];
    if (p.startsWith('/playlist') && list != null) {
      return make('https://www.youtube.com/feeds/videos.xml?playlist_id=$list');
    }
    final m = RegExp(r'^/channel/(UC[\w-]{22})').firstMatch(p);
    final cid = m?.group(1) ?? await _channelId(url, ctx);
    if (cid == null) {
      ctx.note('no se pudo resolver channel_id');
      return null;
    }
    return make('https://www.youtube.com/feeds/videos.xml?channel_id=$cid');
  }

  AbyssalItem _video(SourceDescriptor s, String vid, String title, DateTime now,
      {String? author, DateTime? published, String? body, bool short = false, String? thumb}) {
    final fmt = short ? ContentFormat.video9x16 : ContentFormat.video16x9;
    final base = AbyssalItem.create(
      sourceId: s.id,
      adapterId: id,
      sourceName: s.name,
      title: title,
      canonicalUrl: short ? 'https://www.youtube.com/shorts/$vid' : 'https://www.youtube.com/watch?v=$vid',
      stableKey: vid,
      format: fmt,
      fetchedAt: now,
      author: author,
      publishedAt: published,
      body: body,
      thumbnail: MediaResolver.cleanThumbnail(thumb ?? 'https://i.ytimg.com/vi/$vid/hqdefault.jpg'),
    );
    return MediaResolver.applyEmbed(base, EmbedMatch('youtube', vid, 'https://www.youtube.com/embed/$vid', vertical: short));
  }

  @override
  Future<AdapterResult> fetch(SourceDescriptor source, AdapterContext ctx) async {
    final now = ctx.clock.now();
    final single = source.params['video'];
    if (single is String) {
      var title = source.name;
      String? author;
      final r = await ctx.get(Uri.parse('https://www.youtube.com/oembed?url=${Uri.encodeComponent(source.url)}&format=json'), tag: 'YT');
      if (r != null && r.ok) {
        try {
          final j = jsonDecode(r.text) as Map;
          title = (j['title'] ?? title).toString();
          author = j['author_name']?.toString();
        } catch (e) {
          ctx.parseError('oEmbed ilegible: $e');
        }
      }
      return AdapterResult([_video(source, single, title, now, author: author, short: source.params['short'] == true)], title: title);
    }

    final r = await ctx.get(Uri.parse(source.endpoint), tag: 'YT');
    if (r == null || !r.ok) return AdapterResult.empty;
    final xml.XmlDocument doc;
    try {
      doc = xml.XmlDocument.parse(r.text);
    } catch (e) {
      ctx.parseError('Atom inválido: $e');
      return AdapterResult.empty;
    }
    final root = doc.rootElement;
    var ftitle = FeedParsing.childText(root, 'title');
    final out = <AbyssalItem>[];
    for (final e in root.childElements.where((x) => x.name.local == 'entry').take(40)) {
      try {
        var vid = FeedParsing.childText(e, 'videoId');
        String link = '';
        for (final l in e.childElements.where((x) => x.name.local == 'link')) {
          link = l.getAttribute('href') ?? link;
        }
        if (vid.isEmpty) vid = youtubeId(link) ?? '';
        if (vid.isEmpty) continue;
        final title = collapseWs(FeedParsing.childText(e, 'title'));
        String? author;
        for (final a in e.childElements.where((x) => x.name.local == 'author')) {
          author = FeedParsing.childText(a, 'name');
        }
        String? desc;
        String? thumb;
        for (final d in e.descendantElements) {
          if (d.name.local == 'description') desc ??= d.innerText.trim();
          if (d.name.local == 'thumbnail') thumb ??= d.getAttribute('url');
        }
        out.add(_video(source, vid, title.isEmpty ? 'YouTube $vid' : title, now,
            author: author,
            published: FeedParsing.parseDate(FeedParsing.childText(e, 'published')),
            body: desc == null || desc.isEmpty ? null : clip(desc, 400),
            short: link.contains('/shorts/'),
            thumb: thumb));
      } catch (err) {
        ctx.parseError('entrada ilegible: $err');
      }
    }
    ftitle = collapseWs(ftitle);
    return AdapterResult(out, title: ftitle.isEmpty ? null : ftitle);
  }
}
