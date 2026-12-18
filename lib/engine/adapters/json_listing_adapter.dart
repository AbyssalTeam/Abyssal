import 'dart:convert';

import 'package:abyssal/engine/adapters/feed_parsing.dart';
import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:abyssal/engine/resolver/embed_rules.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';

/// Conector JSON con perfiles: reddit · bluesky · mastodon · lemmy · hn · generic.
///
/// NOTA REDDIT: desde mayo de 2026 el `.json` anónimo devuelve 403. El perfil `reddit` sigue
/// existiendo para endpoints compatibles (OAuth: `params.headers.Authorization`, o espejos);
/// el User-Agent de app y `Accept: application/json` van por defecto.
class JsonListingAdapter extends SourceAdapter {
  const JsonListingAdapter();
  @override
  String get id => 'json';
  @override
  String get displayName => 'JSON (Reddit/Bluesky/Mastodon/Lemmy/HN)';

  static const redditUserAgent = 'android:com.abyssal.app:v0.1 (by /u/abyssal_user)';

  static String? profileFor(Uri u) {
    final h = u.host.toLowerCase();
    final p = u.path;
    if (h.endsWith('reddit.com')) return 'reddit';
    if (h.contains('bsky') && p.startsWith('/xrpc/')) return 'bluesky';
    if (h == 'hn.algolia.com') return 'hn';
    if (p.startsWith('/api/v1/')) return 'mastodon';
    if (RegExp(r'^/api/v[34]/').hasMatch(p)) return 'lemmy';
    if (p.endsWith('.json')) return 'generic';
    return null;
  }

  @override
  double match(Uri url) {
    final h = url.host.toLowerCase().replaceFirst('www.', '');
    if (h == 'news.ycombinator.com') return 0.9;
    if (h == 'bsky.app') return 0.9;
    final prof = profileFor(url);
    if (prof != null) return prof == 'generic' ? 0.7 : 0.92;
    final seg = url.pathSegments.where((x) => x.isNotEmpty).toList();
    if (seg.isNotEmpty && (seg.first.startsWith('@') || seg.first == 'tags' || seg.first == 'c' || seg.first == 'u')) return 0.4;
    return 0;
  }

  SourceDescriptor _desc(Uri url, String sid, String endpoint, String profile, String name, [Map<String, dynamic> extra = const {}]) =>
      SourceDescriptor(id: sid, adapterId: id, url: url.toString(), endpoint: endpoint, name: name, params: {'profile': profile, ...extra});

  @override
  Future<SourceDescriptor?> configure(Uri url, String sid, AdapterContext ctx) async {
    final h = url.host.toLowerCase().replaceFirst('www.', '');
    final seg = url.pathSegments.where((x) => x.isNotEmpty).toList();

    if (h == 'news.ycombinator.com' || h == 'hn.algolia.com') {
      return _desc(url, sid, 'https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=40', 'hn', 'Hacker News');
    }
    if (h == 'bsky.app') {
      const api = 'https://public.api.bsky.app/xrpc';
      if (seg.length >= 2 && seg[0] == 'profile') {
        final actor = seg[1];
        if (seg.length >= 4 && seg[2] == 'feed') {
          var did = actor;
          if (!actor.startsWith('did:')) {
            final r = await ctx.get(Uri.parse('$api/com.atproto.identity.resolveHandle?handle=${Uri.encodeComponent(actor)}'), tag: 'JSON');
            if (r != null && r.ok) {
              try {
                did = ((jsonDecode(r.text) as Map)['did'] ?? actor).toString();
              } catch (e) {
                ctx.parseError('resolveHandle ilegible: $e');
              }
            }
          }
          final feedUri = 'at://$did/app.bsky.feed.generator/${seg[3]}';
          return _desc(url, sid, '$api/app.bsky.feed.getFeed?feed=${Uri.encodeComponent(feedUri)}&limit=50', 'bluesky', 'Bluesky · ${seg[3]}');
        }
        return _desc(url, sid, '$api/app.bsky.feed.getAuthorFeed?actor=${Uri.encodeComponent(actor)}&limit=50&filter=posts_no_replies', 'bluesky', 'Bluesky · @$actor');
      }
      if (seg.length >= 2 && seg[0] == 'hashtag') {
        return _desc(url, sid, '$api/app.bsky.feed.searchPosts?q=${Uri.encodeComponent('#${seg[1]}')}&limit=50&sort=top', 'bluesky', 'Bluesky · #${seg[1]}');
      }
      return null;
    }
    if (h.endsWith('reddit.com')) {
      var path = url.path.isEmpty || url.path == '/' ? '/r/popular/' : url.path;
      if (!path.endsWith('.json')) path = '${path.replaceAll(RegExp(r'/+$'), '')}.json';
      final m = RegExp(r'/r/([^/]+)').firstMatch(path);
      ctx.note('Reddit: el .json anónimo está bloqueado desde 05/2026; funciona con OAuth (params.headers) o espejos');
      return _desc(url, sid, 'https://${url.host}$path', 'reddit', m != null ? 'r/${m.group(1)}' : 'Reddit');
    }
    final prof = profileFor(url);
    if (prof != null) return _desc(url, sid, url.toString(), prof, url.host);

    // Fediverso por URL de página: se verifica con la API antes de aceptar.
    if (seg.isNotEmpty && (seg.first.startsWith('@') || seg.first == 'tags')) {
      final inst = await ctx.get(Uri.parse('https://${url.host}/api/v1/instance'), tag: 'JSON');
      if (inst == null || !inst.ok || !inst.text.trimLeft().startsWith('{')) return null;
      if (seg.first == 'tags' && seg.length > 1) {
        return _desc(url, sid, 'https://${url.host}/api/v1/timelines/tag/${Uri.encodeComponent(seg[1])}?limit=40', 'mastodon', 'Mastodon · #${seg[1]}');
      }
      final acct = seg.first.substring(1);
      final lr = await ctx.get(Uri.parse('https://${url.host}/api/v1/accounts/lookup?acct=${Uri.encodeComponent(acct)}'), tag: 'JSON');
      if (lr == null || !lr.ok) return null;
      try {
        final aid = ((jsonDecode(lr.text) as Map)['id'] ?? '').toString();
        if (aid.isEmpty) return null;
        return _desc(url, sid, 'https://${url.host}/api/v1/accounts/$aid/statuses?limit=40&exclude_replies=true', 'mastodon', 'Mastodon · @$acct');
      } catch (e) {
        ctx.parseError('lookup ilegible: $e');
        return null;
      }
    }
    if (seg.isNotEmpty && (seg.first == 'c' || seg.first == 'u')) {
      for (final v in ['v3', 'v4']) {
        final site = await ctx.get(Uri.parse('https://${url.host}/api/$v/site'), tag: 'JSON');
        if (site != null && site.ok && (site.text.contains('site_view') || site.text.contains('"site"'))) {
          if (seg.first == 'c' && seg.length > 1) {
            return _desc(url, sid, 'https://${url.host}/api/$v/post/list?type_=All&sort=Hot&limit=40&community_name=${Uri.encodeComponent(seg[1])}', 'lemmy', 'Lemmy · !${seg[1]}');
          }
          if (seg.length > 1) {
            return _desc(url, sid, 'https://${url.host}/api/$v/user?username=${Uri.encodeComponent(seg[1])}&sort=New&limit=40', 'lemmy', 'Lemmy · u/${seg[1]}');
          }
        }
      }
    }
    return null;
  }

  @override
  Future<AdapterResult> fetch(SourceDescriptor source, AdapterContext ctx) async {
    final profile = (source.params['profile'] ?? profileFor(Uri.parse(source.endpoint)) ?? 'generic').toString();
    final headers = <String, String>{
      'Accept': 'application/json',
      if (profile == 'reddit') 'User-Agent': redditUserAgent,
      ...Map<String, String>.from(((source.params['headers'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString()))),
    };
    var endpoint = source.endpoint;
    var r = await ctx.get(Uri.parse(endpoint), tag: 'JSON', headers: headers);
    if ((r == null || !r.ok) && profile == 'lemmy' && endpoint.contains('/api/v3/')) {
      endpoint = endpoint.replaceFirst('/api/v3/', '/api/v4/');
      ctx.note('Lemmy: probando API v4');
      r = await ctx.get(Uri.parse(endpoint), tag: 'JSON', headers: headers);
    }
    if (r == null || !r.ok) return AdapterResult.empty;
    final dynamic j;
    try {
      j = jsonDecode(r.text);
    } catch (e) {
      ctx.parseError('JSON inválido: $e');
      return AdapterResult.empty;
    }
    final now = ctx.clock.now();
    final base = Uri.parse(endpoint);
    final out = <AbyssalItem>[];
    void each(Iterable<dynamic> list, AbyssalItem? Function(Map m) f) {
      for (final e in list) {
        if (e is! Map) continue;
        try {
          final it = f(e);
          if (it != null) out.add(it);
        } catch (err) {
          ctx.parseError('$profile: elemento ilegible: $err');
        }
      }
    }

    switch (profile) {
      case 'reddit':
        final kids = _asList(j is Map && j['data'] is Map ? (j['data'] as Map)['children'] : null);
        each(kids.take(60), (m) => _reddit(m['data'] is Map ? m['data'] as Map : m, source, now));
      case 'bluesky':
        final raw = _asList(j is Map ? (j['feed'] ?? j['posts']) : null);
        each(raw.take(60), (m) => _bluesky(m['post'] is Map ? m['post'] as Map : m, source, now));
      case 'mastodon':
        if (j is List) each(j.take(60), (m) => _mastodon(m, source, now));
      case 'lemmy':
        final posts = _asList(j is Map ? j['posts'] : null);
        each(posts.take(60), (m) => _lemmy(m, source, now));
      case 'hn':
        final hits = _asList(j is Map ? j['hits'] : null);
        each(hits, (m) => _hn(m, source, now));
      default:
        each(_firstObjectList(j).take(60), (m) => _generic(m, source, now, base));
    }
    return AdapterResult(out);
  }

  // ───────── helpers ─────────
  AbyssalItem _mk(SourceDescriptor s, DateTime now,
      {required String title, required String url, required ContentFormat format, String? author, String? body, MediaRef? thumb, MediaRef? video,
      List<MediaRef> pages = const [], DateTime? published, Set<String> tags = const {}, double? aspect, Map<String, dynamic> extra = const {}, String? key}) =>
      AbyssalItem.create(
        sourceId: s.id, adapterId: id, sourceName: s.name, title: title, canonicalUrl: url, format: format, fetchedAt: now,
        stableKey: key, aspectRatio: aspect, author: author, body: body, thumbnail: thumb, video: video, pages: pages,
        publishedAt: published, tags: tags, extra: extra,
      );

  static List<dynamic> _asList(dynamic v) => v is List ? v : const [];

  static MediaRef? _img(String? u, {int? w, int? h}) => MediaResolver.cleanThumbnail(u, width: w, height: h);

  static List<dynamic> _firstObjectList(dynamic j, [int depth = 0]) {
    if (j is List && j.isNotEmpty && j.first is Map) return j;
    if (j is Map && depth < 3) {
      for (final v in j.values) {
        final r = _firstObjectList(v, depth + 1);
        if (r.isNotEmpty) return r;
      }
    }
    return const [];
  }

  // ───────── Reddit ─────────
  AbyssalItem? _reddit(Map d, SourceDescriptor s, DateTime now) {
    final title = collapseWs(decodeEntities((d['title'] ?? '').toString()));
    if (title.isEmpty) return null;
    final permalink = (d['permalink'] ?? '').toString();
    final url = permalink.isNotEmpty ? 'https://www.reddit.com$permalink' : (d['url'] ?? '').toString();
    if (url.isEmpty) return null;
    final author = d['author']?.toString();
    final published = d['created_utc'] is num ? DateTime.fromMillisecondsSinceEpoch(((d['created_utc'] as num) * 1000).toInt(), isUtc: true) : null;
    final tags = <String>{if ((d['subreddit'] ?? '').toString().isNotEmpty) d['subreddit'].toString().toLowerCase()};
    final extra = <String, dynamic>{if (d['over_18'] == true) 'nsfw': true};

    // miniatura desde preview
    MediaRef? thumb;
    final prev = ((d['preview'] as Map?)?['images'] as List?)?.firstOrNull;
    if (prev is Map && prev['source'] is Map) {
      final src = prev['source'] as Map;
      thumb = _img(decodeEntities((src['url'] ?? '').toString()), w: (src['width'] as num?)?.toInt(), h: (src['height'] as num?)?.toInt());
    }
    thumb ??= _img((d['thumbnail'] ?? '').toString().startsWith('http') ? d['thumbnail'].toString() : null);

    // galería ordenada
    if (d['is_gallery'] == true && d['gallery_data'] is Map && d['media_metadata'] is Map) {
      final meta = d['media_metadata'] as Map;
      final pages = <MediaRef>[];
      for (final it in ((d['gallery_data'] as Map)['items'] as List? ?? const [])) {
        if (it is! Map) continue;
        final mm = meta[it['media_id']];
        if (mm is! Map || mm['s'] is! Map) continue;
        final sd = mm['s'] as Map;
        final u = decodeEntities((sd['u'] ?? sd['gif'] ?? '').toString());
        if (u.isNotEmpty) pages.add(MediaRef(url: u, width: (sd['x'] as num?)?.toInt(), height: (sd['y'] as num?)?.toInt()));
      }
      if (pages.isNotEmpty) {
        return _mk(s, now, title: title, url: url, format: ContentFormat.gallery, author: author, thumb: thumb ?? pages.first, pages: pages,
            published: published, tags: tags, aspect: pages.first.aspect, extra: extra, key: d['id']?.toString());
      }
    }
    // vídeo alojado en Reddit
    final rv = (d['secure_media'] is Map ? (d['secure_media'] as Map)['reddit_video'] : null) ?? (d['media'] is Map ? (d['media'] as Map)['reddit_video'] : null);
    if (rv is Map) {
      final hls = (rv['hls_url'] ?? '').toString();
      final mp4 = (rv['fallback_url'] ?? '').toString();
      final w = (rv['width'] as num?)?.toInt();
      final h = (rv['height'] as num?)?.toInt();
      final u = hls.isNotEmpty ? decodeEntities(hls) : decodeEntities(mp4);
      if (u.isNotEmpty) {
        final fmt = ContentFormatX.classifyVideo(width: w, height: h);
        return _mk(s, now, title: title, url: url, format: fmt, author: author, thumb: thumb,
            video: MediaRef(url: u, kind: hls.isNotEmpty ? MediaKind.hls : MediaKind.video, width: w, height: h),
            published: published, tags: tags, aspect: (w != null && h != null && h > 0) ? w / h : null, extra: extra, key: d['id']?.toString());
      }
    }
    final ext = (d['url_overridden_by_dest'] ?? d['url'] ?? '').toString();
    final rule = EmbedRules.forUrl(ext);
    if (rule != null) {
      return MediaResolver.applyEmbed(_mk(s, now, title: title, url: url, format: ContentFormat.video16x9, author: author, thumb: thumb, published: published, tags: tags, extra: extra, key: d['id']?.toString()), rule);
    }
    if (isImageUrl(ext) || d['post_hint'] == 'image') {
      final pg = MediaRef(url: ext, width: thumb?.width, height: thumb?.height);
      return _mk(s, now, title: title, url: url, format: ContentFormat.gallery, author: author, thumb: thumb ?? pg, pages: [pg], published: published, tags: tags, aspect: thumb?.aspect, extra: extra, key: d['id']?.toString());
    }
    final self = collapseWs((d['selftext'] ?? '').toString());
    return _mk(s, now, title: title, url: url, format: ContentFormat.textPost, author: author, body: self.isEmpty ? null : clip(self, 600), thumb: thumb, published: published, tags: tags, extra: extra, key: d['id']?.toString());
  }

  // ───────── Bluesky ─────────
  AbyssalItem? _bluesky(Map p, SourceDescriptor s, DateTime now) {
    final rec = (p['record'] as Map?) ?? const {};
    final text = (rec['text'] ?? '').toString().trim();
    final author = (p['author'] as Map?) ?? const {};
    final handle = (author['handle'] ?? '').toString();
    final disp = (author['displayName'] ?? '').toString();
    final uri = (p['uri'] ?? '').toString();
    if (uri.isEmpty || handle.isEmpty) return null;
    final url = 'https://bsky.app/profile/$handle/post/${uri.split('/').last}';

    var fmt = ContentFormat.textPost;
    MediaRef? thumb;
    MediaRef? video;
    var pages = <MediaRef>[];
    double? aspect;
    void media(Map emb) {
      final type = (emb[r'$type'] ?? '').toString();
      if (type.startsWith('app.bsky.embed.images')) {
        for (final im in ((emb['images'] as List?) ?? const [])) {
          if (im is! Map) continue;
          final ar = im['aspectRatio'];
          pages.add(MediaRef(url: (im['fullsize'] ?? im['thumb'] ?? '').toString(), width: (ar is Map ? ar['width'] as num? : null)?.toInt(), height: (ar is Map ? ar['height'] as num? : null)?.toInt()));
        }
        if (pages.isNotEmpty) {
          fmt = ContentFormat.gallery;
          thumb = pages.first;
          aspect = pages.first.aspect;
        }
      } else if (type.startsWith('app.bsky.embed.video')) {
        final pl = (emb['playlist'] ?? '').toString();
        final ar = emb['aspectRatio'];
        final w = (ar is Map ? ar['width'] as num? : null)?.toInt();
        final h = (ar is Map ? ar['height'] as num? : null)?.toInt();
        thumb = _img((emb['thumbnail'] ?? '').toString());
        if (pl.isNotEmpty) {
          fmt = ContentFormatX.classifyVideo(width: w, height: h);
          video = MediaRef(url: pl, kind: MediaKind.hls, width: w, height: h);
          aspect = (w != null && h != null && h > 0) ? w / h : null;
        }
      } else if (type.startsWith('app.bsky.embed.external')) {
        final ex = (emb['external'] as Map?) ?? const {};
        thumb = _img((ex['thumb'] ?? '').toString());
      } else if (type.startsWith('app.bsky.embed.recordWithMedia')) {
        final m = emb['media'];
        if (m is Map) media(m);
      }
    }
    final emb = p['embed'];
    if (emb is Map) media(emb);
    if (text.isEmpty && fmt == ContentFormat.textPost && thumb == null) return null;
    return _mk(s, now, title: text.isEmpty ? '@$handle' : clip(text, 300), url: url, format: fmt, author: disp.isEmpty ? '@$handle' : '$disp (@$handle)',
        body: text.isEmpty ? null : text, thumb: thumb, video: video, pages: pages, aspect: aspect, key: uri,
        published: FeedParsing.parseDate((rec['createdAt'] ?? '').toString()));
  }

  // ───────── Mastodon ─────────
  AbyssalItem? _mastodon(Map raw, SourceDescriptor s, DateTime now) {
    var st = Map<String, dynamic>.from(raw);
    if (st['reblog'] is Map) st = Map<String, dynamic>.from(st['reblog'] as Map);
    final url = (st['url'] ?? st['uri'] ?? '').toString();
    if (url.isEmpty) return null;
    final acct = ((st['account'] as Map?)?['acct'] ?? '').toString();
    var text = htmlToText((st['content'] ?? '').toString());
    final spoiler = (st['spoiler_text'] ?? '').toString().trim();
    if (spoiler.isNotEmpty) text = '⚠ $spoiler\n$text';
    var fmt = ContentFormat.textPost;
    MediaRef? thumb;
    MediaRef? video;
    final pages = <MediaRef>[];
    double? aspect;
    for (final a in ((st['media_attachments'] as List?) ?? const [])) {
      if (a is! Map) continue;
      final ty = (a['type'] ?? '').toString();
      final u = (a['url'] ?? '').toString();
      final pv = (a['preview_url'] ?? '').toString();
      final orig = (a['meta'] is Map ? (a['meta'] as Map)['original'] : null);
      final w = (orig is Map ? orig['width'] as num? : null)?.toInt();
      final h = (orig is Map ? orig['height'] as num? : null)?.toInt();
      if (ty == 'image' && u.isNotEmpty) {
        pages.add(MediaRef(url: u, width: w, height: h));
      } else if ((ty == 'video' || ty == 'gifv') && u.isNotEmpty && video == null) {
        video = MediaRef(url: u, kind: MediaKind.video, width: w, height: h);
        thumb = _img(pv);
        fmt = ContentFormatX.classifyVideo(width: w, height: h);
        aspect = (w != null && h != null && h > 0) ? w / h : null;
      }
    }
    if (video == null && pages.isNotEmpty) {
      fmt = ContentFormat.gallery;
      thumb = pages.first;
      aspect = pages.first.aspect;
    }
    if (text.isEmpty && fmt == ContentFormat.textPost) return null;
    final tags = <String>{for (final t in ((st['tags'] as List?) ?? const [])) if (t is Map) (t['name'] ?? '').toString().toLowerCase()}..remove('');
    return _mk(s, now, title: text.isEmpty ? '@$acct' : clip(text, 300), url: url, format: fmt, author: '@$acct', body: text.isEmpty ? null : text,
        thumb: thumb, video: video, pages: pages, aspect: aspect, tags: tags, published: FeedParsing.parseDate((st['created_at'] ?? '').toString()));
  }

  // ───────── Lemmy ─────────
  AbyssalItem? _lemmy(Map e, SourceDescriptor s, DateTime now) {
    final Map p = e['post'] is Map ? e['post'] as Map : e;
    final Map c = e['community'] is Map ? e['community'] as Map : const {};
    final name = (p['name'] ?? '').toString();
    final ext = (p['url'] ?? '').toString();
    final ap = (p['ap_id'] ?? '').toString();
    final th = (p['thumbnail_url'] ?? '').toString();
    if (name.isEmpty) return null;
    final url = ext.isNotEmpty ? ext : ap;
    if (url.isEmpty) return null;
    var fmt = ContentFormat.textPost;
    MediaRef? thumb = _img(th);
    MediaRef? video;
    final pages = <MediaRef>[];
    if (ext.isNotEmpty && isImageUrl(ext)) {
      fmt = ContentFormat.gallery;
      pages.add(MediaRef(url: ext));
      thumb ??= pages.first;
    } else if (ext.isNotEmpty && isVideoUrl(ext)) {
      fmt = ContentFormat.video16x9;
      video = MediaRef(url: ext, kind: isHlsUrl(ext) ? MediaKind.hls : MediaKind.video);
    }
    final body = collapseWs((p['body'] ?? '').toString());
    final item = _mk(s, now, title: name, url: url, format: fmt, author: '!${c['name'] ?? ''}', body: body.isEmpty ? null : clip(body, 600), thumb: thumb,
        video: video, pages: pages, published: FeedParsing.parseDate((p['published'] ?? '').toString()), key: ap.isEmpty ? url : ap);
    final rule = EmbedRules.forUrl(ext);
    return rule != null ? MediaResolver.applyEmbed(item, rule) : item;
  }

  // ───────── Hacker News ─────────
  AbyssalItem? _hn(Map h, SourceDescriptor s, DateTime now) {
    final title = (h['title'] ?? '').toString();
    final oid = (h['objectID'] ?? '').toString();
    if (title.isEmpty) return null;
    var url = (h['url'] ?? '').toString();
    if (url.isEmpty) url = 'https://news.ycombinator.com/item?id=$oid';
    final item = _mk(s, now, title: title, url: url, format: ContentFormat.textPost, author: '${h['author'] ?? ''} · ${h['points'] ?? 0} pts', key: oid,
        published: FeedParsing.parseDate((h['created_at'] ?? '').toString()));
    final rule = EmbedRules.forUrl(url);
    return rule != null ? MediaResolver.applyEmbed(item, rule) : item;
  }

  // ───────── JSON genérico (autodetecta campos) ─────────
  AbyssalItem? _generic(Map m, SourceDescriptor s, DateTime now, Uri base) {
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = m[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final title = collapseWs(htmlToText(pick(['title', 'name', 'headline', 'text'])));
    final url = absoluteUrl(base, pick(['url', 'link', 'permalink', 'href']));
    if (title.isEmpty || url.isEmpty) return null;
    final img = absoluteUrl(base, pick(['image', 'thumbnail', 'thumb', 'thumbnail_url', 'cover', 'picture']));
    final vid = absoluteUrl(base, pick(['video', 'video_url', 'mp4']));
    final thumb = _img(img);
    if (vid.isNotEmpty && isVideoUrl(vid)) {
      return _mk(s, now, title: title, url: url, format: ContentFormat.video16x9, thumb: thumb, video: MediaRef(url: vid, kind: isHlsUrl(vid) ? MediaKind.hls : MediaKind.video));
    }
    return _mk(s, now, title: title, url: url, format: thumb != null ? ContentFormat.gallery : ContentFormat.textPost, thumb: thumb, pages: thumb != null ? [thumb] : const []);
  }
}
