// ABYSSAL LAB v3 — FYP unificado (versión de prueba, un solo archivo para compilar desde el móvil)
// Fuentes: Bluesky, Mastodon, Lemmy, Hacker News, YouTube, TikTok (enlaces), RSS/Atom/JSON Feed,
// cualquier web (autodescubrimiento + scraper heurístico + OpenGraph) y portales con sesión.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show ImageFilter, PlatformDispatcher;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:xml/xml.dart' as xml;

import 'package:abyssal/bridge/engine_host.dart';
import 'package:abyssal/engine.dart' show LogLevel;
import 'package:abyssal/feed/feed_screen.dart';

// ════════════════════════════════════════════════════════════════════
//  LOG (todo se registra aquí: red, detección, parsers, UI, errores)
// ════════════════════════════════════════════════════════════════════
enum Lv { debug, info, warn, error }

class LogEntry {
  final DateTime t;
  final Lv lv;
  final String cat;
  final String msg;
  LogEntry(this.t, this.lv, this.cat, this.msg);
  String get line =>
      '${t.toIso8601String().substring(11, 23)} ${lv.name.toUpperCase().padRight(5)} [$cat] $msg';
}

class Log extends ChangeNotifier {
  static final Log I = Log._();
  Log._();
  final List<LogEntry> entries = [];
  File? _file;
  Timer? _t;

  Future<void> init() async {
    try {
      final d = await getApplicationDocumentsDirectory();
      final f = File('${d.path}/abyssal.log');
      if (await f.exists() && await f.length() > 1500000) await f.delete();
      _file = f;
      this.i('APP', '=== Nueva sesión ${DateTime.now().toIso8601String()} ===');
      this.i('APP', 'Archivo de log: ${f.path}');
    } catch (err) {
      this.e('APP', 'No se pudo abrir el archivo de log: $err');
    }
  }

  void _add(Lv lv, String cat, String msg) {
    final en = LogEntry(DateTime.now(), lv, cat, msg);
    entries.add(en);
    if (entries.length > 4000) entries.removeRange(0, 1000);
    debugPrint(en.line);
    final f = _file;
    if (f != null) {
      f.writeAsString('${en.line}\n', mode: FileMode.append).then((_) {}, onError: (_) {});
    }
    _t ??= Timer(const Duration(milliseconds: 300), () {
      _t = null;
      notifyListeners();
    });
  }

  void d(String c, String m) => _add(Lv.debug, c, m);
  void i(String c, String m) => _add(Lv.info, c, m);
  void w(String c, String m) => _add(Lv.warn, c, m);
  void e(String c, String m) => _add(Lv.error, c, m);

  void clear() {
    entries.clear();
    notifyListeners();
  }

  String dump(Iterable<LogEntry> list) => list.map((x) => x.line).join('\n');
}

// ════════════════════════════════════════════════════════════════════
//  UTILIDADES
// ════════════════════════════════════════════════════════════════════
String _ws(String t) => t.replaceAll(RegExp(r'\s+'), ' ').trim();

String _dec(String s) {
  if (!s.contains('&')) return s;
  try {
    return html_parser.parseFragment(s).text ?? s;
  } catch (_) {
    return s;
  }
}

String _htmlText(String h) {
  final t = h.replaceAll(RegExp(r'<br\s*/?>'), '\n').replaceAll('</p>', '\n');
  try {
    return (html_parser.parseFragment(t).text ?? '').trim();
  } catch (_) {
    return t;
  }
}

String _abs(Uri base, String u) {
  final t = u.trim();
  if (t.isEmpty) return '';
  try {
    return base.resolve(t).toString();
  } catch (_) {
    return '';
  }
}

String _clip(Object? o, [int n = 600]) {
  final s = '$o';
  return s.length > n ? '${s.substring(0, n)}…' : s;
}

String _short(String u) => u.length > 110 ? '${u.substring(0, 110)}…' : u;

bool _isImgUrl(String u) =>
    RegExp(r'\.(jpe?g|png|gif|webp|avif)(\?|#|$)', caseSensitive: false).hasMatch(u);

bool _isVideoUrl(String u) =>
    RegExp(r'\.(mp4|webm|m3u8|mov)(\?|#|$)', caseSensitive: false).hasMatch(u);

// ════════════════════════════════════════════════════════════════════
//  RED
// ════════════════════════════════════════════════════════════════════
class NetRes {
  final int status;
  final Uint8List bytes;
  final Map<String, String> headers;
  final int ms;
  NetRes(this.status, this.bytes, this.headers, this.ms);
  bool get ok => status >= 200 && status < 300;
  String get text => utf8.decode(bytes, allowMalformed: true);
  String get ctype => (headers['content-type'] ?? '').toLowerCase();
}

class Net {
  static const ua =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  static Future<NetRes?> get(String url,
      {Map<String, String>? headers, int timeout = 12, String tag = 'NET'}) async {
    final sw = Stopwatch()..start();
    try {
      final res = await http
          .get(Uri.parse(url), headers: {
            'User-Agent': ua,
            'Accept': '*/*',
            'Accept-Language': 'en-US,en;q=0.8',
            ...?headers,
          })
          .timeout(Duration(seconds: timeout));
      sw.stop();
      final msg =
          'GET ${_short(url)} → ${res.statusCode} ${res.bodyBytes.length}B ${sw.elapsedMilliseconds}ms';
      if (res.statusCode >= 200 && res.statusCode < 300) {
        Log.I.i(tag, msg);
      } else {
        Log.I.w(tag, msg);
      }
      return NetRes(res.statusCode, res.bodyBytes, res.headers, sw.elapsedMilliseconds);
    } on TimeoutException {
      Log.I.w(tag, 'TIMEOUT (${timeout}s) ${_short(url)}');
      return null;
    } catch (err) {
      Log.I.e(tag, 'ERROR ${_short(url)}: $err');
      return null;
    }
  }
}

// ════════════════════════════════════════════════════════════════════
//  MODELOS
// ════════════════════════════════════════════════════════════════════
enum SKind {
  rss,
  jsonFeed,
  bluesky,
  mastodon,
  lemmy,
  hn,
  ytVideo,
  tiktokVideo,
  html,
  redditFe,
  ogPage,
  media,
  portal,
}

class Source {
  String id;
  String name;
  String url;
  String endpoint;
  SKind kind;
  bool enabled;
  Map<String, dynamic> extra;
  int lastCount = -1;
  String lastNote = '';

  Source({
    required this.id,
    required this.name,
    required this.url,
    required this.endpoint,
    required this.kind,
    this.enabled = true,
    Map<String, dynamic>? extra,
  }) : extra = extra ?? <String, dynamic>{};

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'endpoint': endpoint,
        'kind': kind.name,
        'enabled': enabled,
        'extra': extra,
      };

  factory Source.fromJson(Map<String, dynamic> j) => Source(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? 'Fuente').toString(),
        url: (j['url'] ?? '').toString(),
        endpoint: (j['endpoint'] ?? j['url'] ?? '').toString(),
        kind: SKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => SKind.html),
        enabled: j['enabled'] != false,
        extra: Map<String, dynamic>.from((j['extra'] as Map?) ?? <String, dynamic>{}),
      );
}

enum MK { text, image, video, youtube, tiktok }

class FeedItem {
  final String id;
  final String sourceId;
  final String sourceName;
  final String url;
  String title;
  String thumb;
  String media;
  String author;
  MK kind;
  String? localPath;
  bool inVault;
  bool liked;

  FeedItem({
    required this.id,
    required this.sourceId,
    required this.sourceName,
    required this.url,
    required this.title,
    this.thumb = '',
    this.media = '',
    this.author = '',
    this.kind = MK.text,
    this.localPath,
    this.inVault = false,
    this.liked = false,
  });

  static String mkId(String a, String b) =>
      md5.convert(utf8.encode('$a|$b')).toString().substring(0, 16);

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceId': sourceId,
        'sourceName': sourceName,
        'url': url,
        'title': title,
        'thumb': thumb,
        'media': media,
        'author': author,
        'kind': kind.name,
        'localPath': localPath,
        'inVault': inVault,
        'liked': liked,
      };

  factory FeedItem.fromJson(Map<String, dynamic> j) => FeedItem(
        id: (j['id'] ?? '').toString(),
        sourceId: (j['sourceId'] ?? '').toString(),
        sourceName: (j['sourceName'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        thumb: (j['thumb'] ?? '').toString(),
        media: (j['media'] ?? '').toString(),
        author: (j['author'] ?? '').toString(),
        kind: MK.values.firstWhere((k) => k.name == j['kind'], orElse: () => MK.text),
        localPath: j['localPath']?.toString(),
        inVault: j['inVault'] == true,
        liked: j['liked'] == true,
      );
}

class FetchResult {
  final List<FeedItem> items;
  final String? title;
  FetchResult(this.items, [this.title]);
}

// ════════════════════════════════════════════════════════════════════
//  FETCHER: convierte cada tipo de fuente en FeedItems
// ════════════════════════════════════════════════════════════════════
class _Cand {
  final String url;
  final String title;
  final String img;
  _Cand(this.url, this.title, this.img);
}

class Fetcher {
  static Future<FetchResult> fetch(Source s) async {
    final sw = Stopwatch()..start();
    try {
      final r = await switch (s.kind) {
        SKind.rss => _rss(s),
        SKind.jsonFeed => _rss(s),
        SKind.bluesky => _bsky(s),
        SKind.mastodon => _masto(s),
        SKind.lemmy => _lemmy(s),
        SKind.hn => _hn(s),
        SKind.ytVideo => _ytVideo(s),
        SKind.tiktokVideo => _tiktokVideo(s),
        SKind.html => _html(s),
        SKind.redditFe => _html(s),
        SKind.ogPage => _og(s),
        SKind.media => _media(s),
        SKind.portal => Future.value(FetchResult(<FeedItem>[])),
      };
      s.lastCount = r.items.length;
      if (r.items.isNotEmpty) s.lastNote = '';
      Log.I.i('FETCH', '${s.name} [${s.kind.name}] → ${r.items.length} items (${sw.elapsedMilliseconds}ms)');
      return r;
    } catch (err, st) {
      Log.I.e('FETCH', '${s.name} [${s.kind.name}] EXCEPCIÓN: $err\n${_clip(st, 500)}');
      s.lastCount = 0;
      s.lastNote = _clip(err, 80);
      return FetchResult(<FeedItem>[]);
    }
  }

  // ───────── helpers de detección ─────────
  static String? ytId(String u) {
    final m = RegExp(r'(?:[?&]v=|youtu\.be/|/shorts/|/embed/|/live/)([A-Za-z0-9_-]{11})').firstMatch(u);
    return m?.group(1);
  }

  static bool isYoutubeHost(String u) {
    final h = (Uri.tryParse(u)?.host ?? '').toLowerCase();
    return h.endsWith('youtube.com') || h == 'youtu.be' || h.endsWith('youtube-nocookie.com');
  }

  static Future<String?> ytChannelId(String url) async {
    final r = await Net.get(url,
        headers: {'Cookie': 'CONSENT=YES+1; SOCS=CAI', 'Accept-Language': 'en-US,en;q=0.9'}, tag: 'DET');
    if (r == null || !r.ok) return null;
    final t = r.text;
    final pats = [
      RegExp(r'feeds/videos\.xml\?channel_id=(UC[\w-]{22})'),
      RegExp(r'"channelId":"(UC[\w-]{22})"'),
      RegExp(r'"externalId":"(UC[\w-]{22})"'),
      RegExp(r'channel/(UC[\w-]{22})'),
    ];
    for (final re in pats) {
      final m = re.firstMatch(t);
      if (m != null) return m.group(1);
    }
    return null;
  }

  static bool looksFeed(String body) {
    final h = body.trimLeft();
    final head = h.length > 1500 ? h.substring(0, 1500) : h;
    if (head.contains('<rss') || head.contains('<feed') || head.contains('<rdf:RDF')) return true;
    if (h.startsWith('{') && head.contains('jsonfeed.org')) return true;
    return false;
  }

  static List<String> discoverFeeds(String body, Uri base) {
    final doc = html_parser.parse(body);
    final out = <String>[];
    for (final l in doc.querySelectorAll('link[href]')) {
      final rel = (l.attributes['rel'] ?? '').toLowerCase();
      final type = (l.attributes['type'] ?? '').toLowerCase();
      if (!rel.contains('alternate')) continue;
      if (type.contains('oembed')) continue;
      if (type.contains('rss') ||
          type.contains('atom') ||
          type.contains('feed+json') ||
          type == 'application/xml' ||
          type == 'text/xml') {
        final u = _abs(base, l.attributes['href'] ?? '');
        if (u.isNotEmpty && !out.contains(u)) out.add(u);
      }
    }
    return [
      ...out.where((u) => !u.toLowerCase().contains('comment')),
      ...out.where((u) => u.toLowerCase().contains('comment')),
    ];
  }

  // ───────── RSS / Atom / JSON Feed ─────────
  static Future<FetchResult> _rss(Source s) async {
    final r = await Net.get(s.endpoint, tag: 'FETCH');
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    return parseFeedBody(s, r.text);
  }

  static FetchResult parseFeedBody(Source s, String body) {
    if (body.trimLeft().startsWith('{')) return _jsonFeed(s, body);
    return _xmlFeed(s, body);
  }

  static String _ct(xml.XmlElement e, String local) {
    for (final c in e.childElements) {
      if (c.name.local == local) return c.innerText.trim();
    }
    return '';
  }

  static FetchResult _xmlFeed(Source s, String body) {
    final doc = xml.XmlDocument.parse(body);
    final root = doc.rootElement;
    final base = Uri.tryParse(s.endpoint) ?? Uri.parse('https://example.com');
    String ftitle = '';
    for (final c in root.childElements) {
      if (c.name.local == 'title') {
        ftitle = c.innerText.trim();
        break;
      }
      if (c.name.local == 'channel') {
        ftitle = _ct(c, 'title');
        break;
      }
    }
    final entries = root.descendantElements
        .where((e) => e.name.local == 'item' || e.name.local == 'entry')
        .toList();
    final out = <FeedItem>[];
    for (final e in entries.take(50)) {
      var title = _ws(_dec(_ct(e, 'title')));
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
        final g = _ct(e, 'guid');
        if (g.startsWith('http')) link = g;
      }
      if (link.isEmpty) continue;
      link = _abs(base, link);

      var thumb = '';
      var video = '';
      for (final m in e.descendantElements) {
        final n = m.name.local;
        if (n == 'thumbnail') {
          if (thumb.isEmpty) thumb = m.getAttribute('url') ?? '';
        } else if (n == 'content' || n == 'enclosure') {
          final u = m.getAttribute('url') ?? '';
          if (u.isEmpty) continue;
          final ty = (m.getAttribute('type') ?? '').toLowerCase();
          final med = (m.getAttribute('medium') ?? '').toLowerCase();
          if (ty.startsWith('video') || med == 'video' || _isVideoUrl(u)) {
            if (video.isEmpty) video = u;
          } else if (ty.startsWith('image') || med == 'image' || _isImgUrl(u)) {
            if (thumb.isEmpty) thumb = u;
          }
        }
      }
      var html = '';
      for (final k in ['encoded', 'description', 'summary', 'content']) {
        final v = _ct(e, k);
        if (v.isNotEmpty) {
          html = v;
          break;
        }
      }
      if (thumb.isEmpty && html.isNotEmpty) {
        final m = RegExp(r'''<img[^>]+src=["']([^"']+)["']''', caseSensitive: false).firstMatch(html);
        if (m != null) thumb = _dec(m.group(1)!);
      }
      if (title.isEmpty && html.isNotEmpty) {
        final t = _ws(_htmlText(html));
        title = t.length > 140 ? t.substring(0, 140) : t;
      }
      if (title.isEmpty) title = link;
      thumb = _abs(base, thumb).replaceAll('/236x/', '/736x/');
      if (video.isNotEmpty) video = _abs(base, video);

      var kind = MK.text;
      var media = '';
      final yid = ytId(link);
      if (isYoutubeHost(link) && yid != null) {
        kind = MK.youtube;
        media = yid;
        if (thumb.isEmpty) thumb = 'https://i.ytimg.com/vi/$yid/hqdefault.jpg';
      } else if (video.isNotEmpty) {
        kind = MK.video;
        media = video;
      } else if (thumb.isNotEmpty) {
        kind = MK.image;
      }
      var author = _ct(e, 'creator');
      if (author.isEmpty) {
        for (final a in e.childElements.where((x) => x.name.local == 'author')) {
          author = _ct(a, 'name');
          if (author.isEmpty) author = a.innerText.trim();
        }
      }
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, link),
        sourceId: s.id,
        sourceName: s.name,
        title: title,
        url: link,
        thumb: thumb,
        media: media,
        kind: kind,
        author: author,
      ));
    }
    return FetchResult(out, ftitle.isEmpty ? null : _ws(ftitle));
  }

  static FetchResult _jsonFeed(Source s, String body) {
    final j = jsonDecode(body);
    if (j is! Map) return FetchResult(<FeedItem>[]);
    final items = (j['items'] as List?) ?? [];
    final out = <FeedItem>[];
    for (final it in items.take(50)) {
      if (it is! Map) continue;
      final url = (it['url'] ?? it['external_url'] ?? '').toString();
      if (url.isEmpty) continue;
      var img = (it['image'] ?? it['banner_image'] ?? '').toString();
      var video = '';
      final atts = (it['attachments'] as List?) ?? [];
      for (final a in atts) {
        if (a is! Map) continue;
        final ty = (a['mime_type'] ?? '').toString();
        final u = (a['url'] ?? '').toString();
        if (ty.startsWith('video') && video.isEmpty) video = u;
        if (ty.startsWith('image') && img.isEmpty) img = u;
      }
      var title = _ws((it['title'] ?? '').toString());
      if (title.isEmpty) title = _ws(_htmlText((it['content_html'] ?? it['content_text'] ?? '').toString()));
      if (title.length > 200) title = title.substring(0, 200);
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, url),
        sourceId: s.id,
        sourceName: s.name,
        title: title.isEmpty ? url : title,
        url: url,
        thumb: img,
        media: video,
        kind: video.isNotEmpty ? MK.video : (img.isNotEmpty ? MK.image : MK.text),
      ));
    }
    return FetchResult(out, (j['title'] ?? '').toString());
  }

  // ───────── Bluesky (API pública, sin login) ─────────
  static (MK, String, String) _bskyMedia(Map emb) {
    final type = (emb[r'$type'] ?? '').toString();
    if (type.startsWith('app.bsky.embed.images')) {
      final imgs = (emb['images'] as List?) ?? [];
      if (imgs.isNotEmpty && imgs.first is Map) {
        final im = imgs.first as Map;
        return (MK.image, (im['fullsize'] ?? im['thumb'] ?? '').toString(), '');
      }
    } else if (type.startsWith('app.bsky.embed.video')) {
      final pl = (emb['playlist'] ?? '').toString();
      final th = (emb['thumbnail'] ?? '').toString();
      if (pl.isNotEmpty) return (MK.video, th, pl);
      return (th.isNotEmpty ? MK.image : MK.text, th, '');
    } else if (type.startsWith('app.bsky.embed.external')) {
      final ex = (emb['external'] as Map?) ?? {};
      final th = (ex['thumb'] ?? '').toString();
      return (th.isEmpty ? MK.text : MK.image, th, '');
    } else if (type.startsWith('app.bsky.embed.recordWithMedia')) {
      final m = emb['media'];
      if (m is Map) return _bskyMedia(m);
    }
    return (MK.text, '', '');
  }

  static Future<FetchResult> _bsky(Source s) async {
    final r = await Net.get(s.endpoint, headers: {'Accept': 'application/json'}, tag: 'FETCH');
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final j = jsonDecode(r.text);
    if (j is! Map) return FetchResult(<FeedItem>[]);
    final raw = ((j['feed'] ?? j['posts']) as List?) ?? [];
    final out = <FeedItem>[];
    for (final e in raw.take(60)) {
      if (e is! Map) continue;
      final p = (e['post'] is Map) ? e['post'] as Map : e;
      final rec = (p['record'] as Map?) ?? {};
      final text = (rec['text'] ?? '').toString().trim();
      final author = (p['author'] as Map?) ?? {};
      final handle = (author['handle'] ?? '').toString();
      final disp = (author['displayName'] ?? '').toString();
      final uri = (p['uri'] ?? '').toString();
      if (uri.isEmpty || handle.isEmpty) continue;
      final rkey = uri.split('/').last;
      final url = 'https://bsky.app/profile/$handle/post/$rkey';
      var kind = MK.text;
      var thumb = '';
      var media = '';
      final emb = p['embed'];
      if (emb is Map) {
        final m = _bskyMedia(emb);
        kind = m.$1;
        thumb = m.$2;
        media = m.$3;
      }
      if (text.isEmpty && kind == MK.text) continue;
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, uri),
        sourceId: s.id,
        sourceName: s.name,
        title: text.isEmpty ? '@$handle' : (text.length > 300 ? text.substring(0, 300) : text),
        url: url,
        thumb: thumb,
        media: media,
        kind: kind,
        author: disp.isEmpty ? '@$handle' : '$disp (@$handle)',
      ));
    }
    return FetchResult(out);
  }

  // ───────── Hacker News ─────────
  static Future<FetchResult> _hn(Source s) async {
    final r = await Net.get(s.endpoint, headers: {'Accept': 'application/json'}, tag: 'FETCH');
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final j = jsonDecode(r.text);
    final hits = (j is Map ? j['hits'] as List? : null) ?? [];
    final out = <FeedItem>[];
    for (final h in hits) {
      if (h is! Map) continue;
      final title = (h['title'] ?? '').toString();
      final oid = (h['objectID'] ?? '').toString();
      var url = (h['url'] ?? '').toString();
      if (url.isEmpty) url = 'https://news.ycombinator.com/item?id=$oid';
      if (title.isEmpty) continue;
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, oid),
        sourceId: s.id,
        sourceName: s.name,
        title: title,
        url: url,
        author: '${h['author'] ?? ''} · ${h['points'] ?? 0} pts',
      ));
    }
    return FetchResult(out);
  }

  // ───────── Mastodon (API pública) ─────────
  static Future<FetchResult> _masto(Source s) async {
    final r = await Net.get(s.endpoint, headers: {'Accept': 'application/json'}, tag: 'FETCH');
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final j = jsonDecode(r.text);
    if (j is! List) {
      s.lastNote = 'respuesta no es una lista';
      return FetchResult(<FeedItem>[]);
    }
    final out = <FeedItem>[];
    for (final raw in j.take(60)) {
      if (raw is! Map) continue;
      var st = Map<String, dynamic>.from(raw);
      if (st['reblog'] is Map) st = Map<String, dynamic>.from(st['reblog'] as Map);
      final url = (st['url'] ?? st['uri'] ?? '').toString();
      if (url.isEmpty) continue;
      final acct = ((st['account'] as Map?)?['acct'] ?? '').toString();
      var text = _htmlText((st['content'] ?? '').toString());
      final spoiler = (st['spoiler_text'] ?? '').toString().trim();
      if (spoiler.isNotEmpty) text = '⚠ $spoiler\n$text';
      var kind = MK.text;
      var thumb = '';
      var media = '';
      final atts = (st['media_attachments'] as List?) ?? [];
      for (final a in atts) {
        if (a is! Map) continue;
        final ty = (a['type'] ?? '').toString();
        final u = (a['url'] ?? '').toString();
        final pv = (a['preview_url'] ?? '').toString();
        if (ty == 'image') {
          kind = MK.image;
          thumb = u.isNotEmpty ? u : pv;
          break;
        }
        if ((ty == 'video' || ty == 'gifv') && u.isNotEmpty) {
          kind = MK.video;
          media = u;
          thumb = pv;
          break;
        }
      }
      if (text.isEmpty && kind == MK.text) continue;
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, url),
        sourceId: s.id,
        sourceName: s.name,
        title: text.isEmpty ? '@$acct' : (text.length > 300 ? text.substring(0, 300) : text),
        url: url,
        thumb: thumb,
        media: media,
        kind: kind,
        author: '@$acct',
      ));
    }
    return FetchResult(out);
  }

  // ───────── Lemmy (API v3 con fallback a v4) ─────────
  static Future<FetchResult> _lemmy(Source s) async {
    var ep = s.endpoint;
    var r = await Net.get(ep, headers: {'Accept': 'application/json'}, tag: 'FETCH');
    if ((r == null || !r.ok) && ep.contains('/api/v3/')) {
      ep = ep.replaceFirst('/api/v3/', '/api/v4/');
      Log.I.w('FETCH', 'Lemmy: probando API v4 → ${_short(ep)}');
      r = await Net.get(ep, headers: {'Accept': 'application/json'}, tag: 'FETCH');
      if (r != null && r.ok) s.endpoint = ep;
    }
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final j = jsonDecode(r.text);
    if (j is! Map) return FetchResult(<FeedItem>[]);
    final posts = (j['posts'] as List?) ?? [];
    final out = <FeedItem>[];
    for (final e in posts.take(60)) {
      if (e is! Map) continue;
      final Map p = e['post'] is Map ? e['post'] as Map : e;
      final Map c = e['community'] is Map ? e['community'] as Map : <String, dynamic>{};
      final name = (p['name'] ?? '').toString();
      final ext = (p['url'] ?? '').toString();
      final ap = (p['ap_id'] ?? '').toString();
      final th = (p['thumbnail_url'] ?? '').toString();
      if (name.isEmpty) continue;
      var kind = MK.text;
      var thumb = '';
      var media = '';
      if (ext.isNotEmpty && _isImgUrl(ext)) {
        kind = MK.image;
        thumb = ext;
      } else if (ext.isNotEmpty && _isVideoUrl(ext)) {
        kind = MK.video;
        media = ext;
        thumb = th;
      } else if (th.isNotEmpty) {
        kind = MK.image;
        thumb = th;
      }
      final url = ext.isNotEmpty ? ext : ap;
      if (url.isEmpty) continue;
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, ap.isEmpty ? url : ap),
        sourceId: s.id,
        sourceName: s.name,
        title: name,
        url: url,
        thumb: thumb,
        media: media,
        kind: kind,
        author: '!${c['name'] ?? ''}',
      ));
    }
    return FetchResult(out);
  }

  // ───────── Vídeos sueltos: YouTube / TikTok ─────────
  static Future<FetchResult> _ytVideo(Source s) async {
    final id = ytId(s.url);
    if (id == null) return FetchResult(<FeedItem>[]);
    var title = s.name;
    var author = '';
    final r = await Net.get(
        'https://www.youtube.com/oembed?url=${Uri.encodeComponent(s.url)}&format=json',
        tag: 'FETCH',
        timeout: 8);
    if (r != null && r.ok) {
      try {
        final j = jsonDecode(r.text) as Map;
        title = (j['title'] ?? title).toString();
        author = (j['author_name'] ?? '').toString();
      } catch (_) {}
    }
    return FetchResult([
      FeedItem(
        id: FeedItem.mkId(s.id, id),
        sourceId: s.id,
        sourceName: s.name,
        title: title,
        url: 'https://www.youtube.com/watch?v=$id',
        thumb: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
        media: id,
        kind: MK.youtube,
        author: author,
      )
    ], title);
  }

  static Future<FetchResult> _tiktokVideo(Source s) async {
    final r = await Net.get('https://www.tiktok.com/oembed?url=${Uri.encodeComponent(s.url)}',
        tag: 'FETCH', timeout: 10);
    if (r == null || !r.ok) {
      s.lastNote = 'oEmbed HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final j = jsonDecode(r.text);
    if (j is! Map) return FetchResult(<FeedItem>[]);
    var id = (j['embed_product_id'] ?? '').toString();
    if (id.isEmpty) {
      final m = RegExp(r'(?:player/v1/|data-video-id=")(\d+)').firstMatch((j['html'] ?? '').toString());
      id = m?.group(1) ?? '';
    }
    if (id.isEmpty) {
      final m = RegExp(r'/video/(\d+)').firstMatch(s.url);
      id = m?.group(1) ?? '';
    }
    if (id.isEmpty) {
      s.lastNote = 'sin id de vídeo en oEmbed';
      return FetchResult(<FeedItem>[]);
    }
    final authorUrl = (j['author_url'] ?? '').toString();
    final title = (j['title'] ?? 'TikTok').toString();
    return FetchResult([
      FeedItem(
        id: FeedItem.mkId(s.id, id),
        sourceId: s.id,
        sourceName: s.name,
        title: title.isEmpty ? 'TikTok' : title,
        url: authorUrl.isNotEmpty ? '$authorUrl/video/$id' : s.url,
        thumb: (j['thumbnail_url'] ?? '').toString(),
        media: id,
        kind: MK.tiktok,
        author: (j['author_name'] ?? '').toString(),
      )
    ], title.isEmpty ? 'TikTok' : title);
  }

  static Future<FetchResult> _media(Source s) async {
    final isVid = _isVideoUrl(s.endpoint);
    return FetchResult([
      FeedItem(
        id: FeedItem.mkId(s.id, s.endpoint),
        sourceId: s.id,
        sourceName: s.name,
        title: s.name,
        url: s.endpoint,
        thumb: isVid ? '' : s.endpoint,
        media: isVid ? s.endpoint : '',
        kind: isVid ? MK.video : MK.image,
      )
    ]);
  }

  // ───────── OpenGraph ─────────
  static String _meta(String body, List<String> keys) {
    for (final k in keys) {
      final a = RegExp(
              '<meta[^>]+(?:property|name)=["\']$k["\'][^>]*content=["\']([^"\']*)["\']',
              caseSensitive: false)
          .firstMatch(body);
      if (a != null && a.group(1)!.trim().isNotEmpty) return _dec(a.group(1)!.trim());
      final b = RegExp(
              '<meta[^>]+content=["\']([^"\']*)["\'][^>]*(?:property|name)=["\']$k["\']',
              caseSensitive: false)
          .firstMatch(body);
      if (b != null && b.group(1)!.trim().isNotEmpty) return _dec(b.group(1)!.trim());
    }
    return '';
  }

  static FeedItem? ogItem(Source s, String body, Uri base) {
    final head = body.length > 300000 ? body.substring(0, 300000) : body;
    var title = _meta(head, ['og:title', 'twitter:title']);
    if (title.isEmpty) {
      final m = RegExp(r'<title[^>]*>([^<]*)</title>', caseSensitive: false, dotAll: true).firstMatch(head);
      title = _ws(_dec(m?.group(1) ?? ''));
    }
    final img = _abs(base, _meta(head, ['og:image', 'og:image:url', 'twitter:image']));
    final vid = _abs(base, _meta(head, ['og:video:url', 'og:video', 'og:video:secure_url']));
    if (title.isEmpty && img.isEmpty) return null;
    final isDirectVid = vid.isNotEmpty && _isVideoUrl(vid);
    return FeedItem(
      id: FeedItem.mkId(s.id, base.toString()),
      sourceId: s.id,
      sourceName: s.name,
      title: title.isEmpty ? base.host : title,
      url: base.toString(),
      thumb: img,
      media: isDirectVid ? vid : '',
      kind: isDirectVid ? MK.video : (img.isNotEmpty ? MK.image : MK.text),
    );
  }

  static Future<FetchResult> _og(Source s) async {
    final r = await Net.get(s.endpoint, tag: 'FETCH');
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final it = ogItem(s, r.text, Uri.parse(s.endpoint));
    return FetchResult(it == null ? <FeedItem>[] : [it]);
  }

  static Future<String?> ogImage(String url) async {
    final r = await Net.get(url, timeout: 7, tag: 'OG');
    if (r == null || !r.ok || !r.ctype.contains('html')) return null;
    final body = r.text;
    final head = body.length > 250000 ? body.substring(0, 250000) : body;
    final img = _meta(head, ['og:image', 'og:image:url', 'twitter:image']);
    if (img.isEmpty) return null;
    final u = _abs(Uri.parse(url), img);
    return u.isEmpty ? null : u;
  }

  // ───────── HTML (selectores manuales o heurística automática) ─────────
  static Future<FetchResult> _html(Source s) async {
    final r = await Net.get(s.endpoint, tag: 'FETCH');
    if (r == null || !r.ok) {
      s.lastNote = 'HTTP ${r?.status ?? 'sin respuesta'}';
      return FetchResult(<FeedItem>[]);
    }
    final base = Uri.parse(s.endpoint);
    var items = htmlItems(s, r.text, base);
    if (s.kind == SKind.redditFe) {
      items = items.map((it) {
        final u = Uri.tryParse(it.url);
        if (u != null && u.host == base.host && u.path.startsWith('/r/')) {
          return FeedItem(
            id: it.id,
            sourceId: it.sourceId,
            sourceName: it.sourceName,
            url: 'https://www.reddit.com${u.path}',
            title: it.title,
            thumb: it.thumb,
            media: it.media,
            kind: it.kind,
            author: it.author,
          );
        }
        return it;
      }).toList();
    }
    return FetchResult(items);
  }

  static dom.Element? _par(dom.Node n) {
    final p = n.parent;
    return p is dom.Element ? p : null;
  }

  static String _imgSrc(dom.Element? img) {
    if (img == null) return '';
    for (final k in ['data-src', 'data-lazy-src', 'data-original', 'data-srcset', 'srcset', 'src']) {
      var v = (img.attributes[k] ?? '').trim();
      if (v.isEmpty) continue;
      if (k.contains('srcset')) v = v.split(',').first.trim().split(' ').first;
      if (v.startsWith('data:')) continue;
      if (RegExp(r'(sprite|icon|logo|pixel|blank|spacer)', caseSensitive: false).hasMatch(v)) continue;
      return v;
    }
    return '';
  }

  static List<FeedItem> htmlItems(Source s, String body, Uri base) {
    final doc = html_parser.parse(body);
    final out = <FeedItem>[];
    final seenUrls = <String>{};

    void add(String href, String title, String src) {
      final u = _abs(base, href);
      if (u.isEmpty || u == base.toString() || !seenUrls.add(u)) return;
      final img = _abs(base, src);
      out.add(FeedItem(
        id: FeedItem.mkId(s.id, u),
        sourceId: s.id,
        sourceName: s.name,
        title: title,
        url: u,
        thumb: img,
        kind: img.isNotEmpty ? MK.image : MK.text,
      ));
    }

    final itemSel = (s.extra['itemSel'] ?? '').toString();
    if (itemSel.isNotEmpty) {
      final linkSel = (s.extra['linkSel'] ?? 'a[href]').toString();
      final titleSel = (s.extra['titleSel'] ?? 'h1, h2, h3, a').toString();
      final imgSel = (s.extra['imgSel'] ?? 'img').toString();
      for (final n in doc.querySelectorAll(itemSel).take(60)) {
        final a = n.querySelector(linkSel);
        final href = (a?.attributes['href'] ?? '').trim();
        if (href.isEmpty || href.startsWith('#') || href.startsWith('javascript:')) continue;
        var title = _ws(n.querySelector(titleSel)?.text ?? '');
        if (title.isEmpty) title = _ws(a?.text ?? '');
        if (title.isEmpty) title = (a?.attributes['title'] ?? '').trim();
        if (title.isEmpty) continue;
        add(href, title, _imgSrc(n.querySelector(imgSel)));
      }
      Log.I.i('PARSE', 'selectores manuales "$itemSel" → ${out.length} items');
      if (out.length >= 2) return out;
      out.clear();
      seenUrls.clear();
    }

    // Heurística: agrupa enlaces por la "firma" de su tarjeta contenedora.
    final groups = <String, List<_Cand>>{};
    var visited = 0;
    for (final a in doc.querySelectorAll('a[href]')) {
      if (++visited > 1500) break;
      final href = (a.attributes['href'] ?? '').trim();
      if (href.isEmpty ||
          href.startsWith('#') ||
          href.startsWith('javascript:') ||
          href.startsWith('mailto:') ||
          href.startsWith('tel:')) {
        continue;
      }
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
      if (h != null) title = _ws(h.text ?? '');
      if (title.length < 6) title = _ws(a.text ?? '');
      final imgEl = card.querySelector('img');
      if (title.length < 6) title = _ws(a.attributes['title'] ?? imgEl?.attributes['alt'] ?? '');
      final src = _imgSrc(imgEl);
      if (title.length < 8 && src.isEmpty) continue;
      if (title.isEmpty) title = Uri.tryParse(_abs(base, href))?.pathSegments.lastOrNull ?? href;
      final sig = '${card.localName}|${card.attributes['class'] ?? ''}';
      groups.putIfAbsent(sig, () => <_Cand>[]).add(_Cand(href, title, src));
    }
    String? best;
    var bestScore = 0.0;
    groups.forEach((sig, list) {
      final distinct = list.map((c) => c.url).toSet().length;
      final imgs = list.where((c) => c.img.isNotEmpty).length;
      final score = distinct + imgs * 0.5;
      if (distinct >= 3 && score > bestScore) {
        bestScore = score;
        best = sig;
      }
    });
    if (best == null) {
      Log.I.w('PARSE', 'heurística: ningún grupo repetido de tarjetas (${groups.length} grupos)');
      return out;
    }
    Log.I.i('PARSE', 'heurística: firma "${_clip(best, 80)}" (${groups[best]!.length} candidatos)');
    for (final c in groups[best]!.take(60)) {
      add(c.url, c.title, c.img);
    }
    return out;
  }
}

// ════════════════════════════════════════════════════════════════════
//  DETECTOR: pega cualquier enlace y se configura solo
// ════════════════════════════════════════════════════════════════════
class Detector {
  static const _portalHosts = [
    'x.com',
    'twitter.com',
    'instagram.com',
    'threads.net',
    'threads.com',
    'facebook.com',
    'fb.com',
    'linkedin.com',
    'snapchat.com',
    'kick.com',
    'twitch.tv',
    'discord.com',
  ];
  static const _lemmyHosts = {
    'lemmy.world',
    'lemmy.ml',
    'sh.itjust.works',
    'beehaw.org',
    'programming.dev',
    'lemm.ee',
    'feddit.de',
    'lemmy.ca',
  };
  static const _mastoHosts = {
    'mastodon.social',
    'mastodon.online',
    'fosstodon.org',
    'hachyderm.io',
    'mas.to',
    'infosec.exchange',
    'mstdn.social',
  };

  static Source _mk(String url, String endpoint, SKind kind, {String? name, Map<String, dynamic>? extra}) =>
      Source(
        id: 's_${DateTime.now().microsecondsSinceEpoch}',
        name: name ?? (Uri.tryParse(url)?.host ?? url),
        url: url,
        endpoint: endpoint,
        kind: kind,
        extra: extra,
      );

  static Source _portal(String input, String why) {
    Log.I.w('DET', 'Sin extracción abierta ($why) → se guarda como PORTAL (WebView con sesión).');
    final s = _mk(input, input, SKind.portal);
    s.extra['count'] = 0;
    s.lastCount = 0;
    s.lastNote = why;
    return s;
  }

  static Future<Source?> _validate(Source s, String why) async {
    final fr = await Fetcher.fetch(s);
    Log.I.i('DET', '  ↳ ${s.kind.name} ${_short(s.endpoint)}: ${fr.items.length} items ($why)');
    if (fr.items.isEmpty) return null;
    final t = fr.title;
    if (t != null && t.trim().isNotEmpty && s.kind != SKind.html) s.name = _ws(t);
    s.extra['count'] = fr.items.length;
    return s;
  }

  static Future<Source?> detect(String raw, {List<String> redditFrontends = const []}) async {
    try {
      return await _detect(raw, redditFrontends);
    } catch (err, st) {
      Log.I.e('DET', 'EXCEPCIÓN en detección: $err\n${_clip(st, 500)}');
      return null;
    }
  }

  static Future<Source?> _detect(String raw, List<String> frontends) async {
    final L = Log.I;
    var input = raw.trim();
    L.i('DET', '━━ Detección: "$input"');
    if (input.isEmpty) return null;
    final rs = RegExp(r'^/?r/([A-Za-z0-9_+]+)/?$').firstMatch(input);
    if (rs != null) input = 'https://www.reddit.com/r/${rs.group(1)}/';
    final bs = RegExp(r'^@?([a-z0-9-]+(?:\.[a-z0-9-]+)*\.bsky\.social)$', caseSensitive: false).firstMatch(input);
    if (bs != null) input = 'https://bsky.app/profile/${bs.group(1)}';
    if (!input.startsWith('http://') && !input.startsWith('https://')) input = 'https://$input';
    final uri = Uri.tryParse(input);
    if (uri == null || uri.host.isEmpty || !uri.host.contains('.')) {
      L.e('DET', 'URL inválida (sin host válido): $input');
      return null;
    }
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www\.|m\.|mobile\.)'), '');
    L.i('DET', 'host=$host path=${uri.path} query=${uri.query}');

    if (host == 'youtube.com' || host == 'youtu.be' || host == 'music.youtube.com' || host == 'youtube-nocookie.com') {
      return _youtube(input, uri, host);
    }
    if (host.endsWith('tiktok.com')) return _tiktok(input, uri, host);
    if (host.endsWith('reddit.com') ||
        host == 'redd.it' ||
        host.contains('teddit') ||
        host.contains('redlib') ||
        host.contains('libreddit')) {
      return _reddit(input, uri, host, frontends);
    }
    if (host == 'bsky.app') {
      final b = await _bluesky(input, uri);
      if (b != null) return b;
    }
    if (host == 'news.ycombinator.com' || host == 'hn.algolia.com') {
      L.i('DET', 'Hacker News → API Algolia');
      return _validate(
          _mk(input, 'https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=40', SKind.hn,
              name: 'Hacker News'),
          'hn');
    }
    if (host.contains('pinterest.')) {
      final seg = uri.pathSegments.where((x) => x.isNotEmpty).toList();
      String? feed;
      if (seg.length == 1) feed = 'https://www.pinterest.com/${seg[0]}/feed.rss';
      if (seg.length >= 2) feed = 'https://www.pinterest.com/${seg[0]}/${seg[1]}.rss';
      if (feed != null) {
        final s = await _validate(_mk(input, feed, SKind.rss), 'pinterest rss');
        if (s != null) return s;
      }
      return _portal(input, 'Pinterest sin RSS accesible');
    }
    if (host.endsWith('tumblr.com')) {
      final s = await _validate(_mk(input, 'https://${uri.host}/rss', SKind.rss), 'tumblr rss');
      if (s != null) return s;
    }
    if (_portalHosts.any((p) => host == p || host.endsWith('.$p'))) {
      return _portal(input, '$host no ofrece feed abierto (anti-scraping/firmado)');
    }
    if (_isImgUrl(uri.path) || _isVideoUrl(uri.path)) {
      L.i('DET', 'Enlace directo a medio por extensión');
      final s = _mk(input, input, SKind.media, name: uri.pathSegments.lastOrNull ?? host);
      s.extra['count'] = 1;
      return s;
    }
    return _generic(input, uri, host);
  }

  // ───── YouTube ─────
  static Future<Source?> _youtube(String input, Uri uri, String host) async {
    final L = Log.I;
    final vid = Fetcher.ytId(input);
    final list = uri.queryParameters['list'];
    final isVideoPath = host == 'youtu.be' ||
        uri.path.startsWith('/watch') ||
        uri.path.startsWith('/shorts') ||
        uri.path.startsWith('/embed') ||
        uri.path.startsWith('/live');
    if (vid != null && isVideoPath) {
      L.i('DET', 'YouTube: vídeo individual $vid');
      final s = await _validate(_mk(input, input, SKind.ytVideo, name: 'YouTube $vid'), 'yt video');
      return s ?? _portal(input, 'no se pudo preparar el vídeo');
    }
    String? feed;
    if (uri.path.startsWith('/playlist') && list != null) {
      feed = 'https://www.youtube.com/feeds/videos.xml?playlist_id=$list';
      L.i('DET', 'YouTube: lista de reproducción $list');
    } else {
      final m = RegExp(r'^/channel/(UC[\w-]{22})').firstMatch(uri.path);
      var cid = m?.group(1);
      if (cid == null) {
        L.i('DET', 'YouTube: resolviendo channel_id desde la página…');
        cid = await Fetcher.ytChannelId(input);
      }
      if (cid != null) {
        feed = 'https://www.youtube.com/feeds/videos.xml?channel_id=$cid';
        L.i('DET', 'YouTube: canal $cid');
      }
    }
    if (feed != null) {
      final s = await _validate(_mk(input, feed, SKind.rss), 'youtube atom');
      if (s != null) return s;
    }
    return _portal(input, 'YouTube: no se pudo resolver feed');
  }

  // ───── TikTok ─────
  static Future<Source?> _tiktok(String input, Uri uri, String host) async {
    final isVideo = uri.path.contains('/video/') ||
        host.startsWith('vm.') ||
        host.startsWith('vt.') ||
        uri.path.startsWith('/t/');
    if (isVideo) {
      Log.I.i('DET', 'TikTok: vídeo individual → oEmbed oficial');
      final s = await _validate(_mk(input, input, SKind.tiktokVideo, name: 'TikTok'), 'tiktok oembed');
      if (s != null) return s;
    }
    Log.I.w('DET', 'TikTok no publica feeds de perfil/hashtag/FYP (endpoints firmados). Solo vídeos sueltos vía oEmbed.');
    return _portal(input, 'TikTok: perfil/hashtag/FYP solo por portal con sesión');
  }

  // ───── Reddit (cerrado: .json mayo-2026, RSS 13-nov-2026) ─────
  static Future<Source?> _reddit(String input, Uri uri, String host, List<String> frontends) async {
    final L = Log.I;
    var path = uri.path;
    if (path.isEmpty || path == '/') path = '/r/popular/';
    L.w('DET',
        'Reddit: .json cerrado (05/2026) y .rss cerrado (13/11/2026). Probando frontends (Redlib/Teddit) + fallback a portal.');
    final cands = <String>[];
    if (host.contains('teddit') || host.contains('redlib') || host.contains('libreddit')) cands.add(host);
    for (final f in frontends) {
      final h = f.trim();
      if (h.isNotEmpty && !cands.contains(h)) cands.add(h);
    }
    final m = RegExp(r'/r/([^/]+)').firstMatch(path);
    final name = m != null ? 'r/${m.group(1)}' : 'Reddit';
    for (final inst in cands.take(6)) {
      final s = _mk(input, 'https://$inst$path', SKind.redditFe, name: '$name · $inst', extra: {
        'itemSel': '.post',
        'titleSel': '.post_title, h2, .title',
        'linkSel': '.post_title a, a.post_title, .title a, a[href*="/comments/"]',
        'imgSel': 'img',
      });
      final ok = await _validate(s, 'frontend $inst');
      if (ok != null) return ok;
    }
    return _portal(input, 'Reddit: ningún frontend respondió');
  }

  // ───── Bluesky ─────
  static Future<Source?> _bluesky(String input, Uri uri) async {
    final L = Log.I;
    final seg = uri.pathSegments.where((x) => x.isNotEmpty).toList();
    const api = 'https://public.api.bsky.app/xrpc';
    String? ep;
    String name = 'Bluesky';
    if (seg.length >= 2 && seg[0] == 'profile') {
      final actor = seg[1];
      if (seg.length >= 4 && seg[2] == 'feed') {
        var did = actor;
        if (!actor.startsWith('did:')) {
          final r = await Net.get('$api/com.atproto.identity.resolveHandle?handle=${Uri.encodeComponent(actor)}', tag: 'DET');
          if (r != null && r.ok) {
            try {
              did = ((jsonDecode(r.text) as Map)['did'] ?? actor).toString();
            } catch (_) {}
          }
        }
        final feedUri = 'at://$did/app.bsky.feed.generator/${seg[3]}';
        ep = '$api/app.bsky.feed.getFeed?feed=${Uri.encodeComponent(feedUri)}&limit=50';
        name = 'Bluesky · ${seg[3]}';
      } else {
        ep = '$api/app.bsky.feed.getAuthorFeed?actor=${Uri.encodeComponent(actor)}&limit=50&filter=posts_no_replies';
        name = 'Bluesky · @$actor';
      }
    } else if (seg.length >= 2 && seg[0] == 'hashtag') {
      ep = '$api/app.bsky.feed.searchPosts?q=${Uri.encodeComponent('#${seg[1]}')}&limit=50&sort=top';
      name = 'Bluesky · #${seg[1]}';
    }
    if (ep == null) return null;
    L.i('DET', 'Bluesky → API pública AppView');
    return _validate(_mk(input, ep, SKind.bluesky, name: name), 'bluesky');
  }

  // ───── Fediverso (Mastodon / Lemmy) ─────
  static Future<String?> _lemmyApi(String host) async {
    for (final v in ['v3', 'v4']) {
      final r = await Net.get('https://$host/api/$v/site', tag: 'DET', timeout: 8);
      if (r != null && r.ok && (r.text.contains('site_view') || r.text.contains('"site"'))) return v;
    }
    return null;
  }

  static Future<bool> _isMastodon(String host) async {
    final r = await Net.get('https://$host/api/v1/instance', tag: 'DET', timeout: 8);
    return r != null && r.ok && r.text.trimLeft().startsWith('{');
  }

  static Future<Source?> _fediverse(String input, Uri uri, String host) async {
    final L = Log.I;
    final seg = uri.pathSegments.where((x) => x.isNotEmpty).toList();
    final first = seg.isNotEmpty ? seg.first : '';
    final mastoPath = first.startsWith('@') || first == 'tags' || first == 'explore';
    final lemmyPath = first == 'c' || first == 'u' || first == 'communities';
    final isMH = _mastoHosts.contains(host);
    final isLH = _lemmyHosts.contains(host);
    if (!(mastoPath || lemmyPath || isMH || isLH)) return null;
    L.i('DET', 'Posible fediverso (mastoPath=$mastoPath lemmyPath=$lemmyPath)');

    if (lemmyPath || isLH) {
      final ver = await _lemmyApi(uri.host);
      if (ver != null) {
        L.i('DET', 'Lemmy detectado (API $ver)');
        String ep = 'https://${uri.host}/api/$ver/post/list?type_=All&sort=Hot&limit=40';
        var name = 'Lemmy · ${uri.host}';
        if (first == 'c' && seg.length > 1) {
          ep += '&community_name=${Uri.encodeComponent(seg[1])}';
          name = 'Lemmy · !${seg[1]}';
        } else if (first == 'u' && seg.length > 1) {
          ep = 'https://${uri.host}/api/$ver/user?username=${Uri.encodeComponent(seg[1])}&sort=New&limit=40';
          name = 'Lemmy · u/${seg[1]}';
        }
        final s = await _validate(_mk(input, ep, SKind.lemmy, name: name), 'lemmy');
        if (s != null) return s;
      }
    }
    if (mastoPath || isMH) {
      if (await _isMastodon(uri.host)) {
        L.i('DET', 'Mastodon detectado');
        String? ep;
        var name = 'Mastodon · ${uri.host}';
        if (first.startsWith('@') && first.length > 1) {
          final acct = first.substring(1);
          final r = await Net.get('https://${uri.host}/api/v1/accounts/lookup?acct=${Uri.encodeComponent(acct)}', tag: 'DET');
          if (r != null && r.ok) {
            try {
              final id = ((jsonDecode(r.text) as Map)['id'] ?? '').toString();
              if (id.isNotEmpty) {
                ep = 'https://${uri.host}/api/v1/accounts/$id/statuses?limit=40&exclude_replies=true';
                name = 'Mastodon · @$acct';
              }
            } catch (_) {}
          }
        } else if (first == 'tags' && seg.length > 1) {
          ep = 'https://${uri.host}/api/v1/timelines/tag/${Uri.encodeComponent(seg[1])}?limit=40';
          name = 'Mastodon · #${seg[1]}';
        } else {
          ep = 'https://${uri.host}/api/v1/trends/statuses?limit=40';
          name = 'Mastodon · tendencias (${uri.host})';
        }
        if (ep != null) {
          final s = await _validate(_mk(input, ep, SKind.mastodon, name: name), 'mastodon');
          if (s != null) return s;
        }
      }
    }
    return null;
  }

  // ───── Genérico: cualquier página ─────
  static Future<Source?> _generic(String input, Uri uri, String host) async {
    final L = Log.I;
    final fed = await _fediverse(input, uri, host);
    if (fed != null) return fed;

    final r = await Net.get(input, tag: 'DET');
    if (r == null) {
      L.e('DET', 'Sin respuesta de $host');
      return null;
    }
    if (!r.ok) {
      return _portal(input, 'HTTP ${r.status} (bloquea clientes anónimos)');
    }
    final ct = r.ctype;
    final body = r.text;
    if (ct.startsWith('image/') || ct.startsWith('video/')) {
      L.i('DET', 'Content-Type $ct → medio directo');
      final s = _mk(input, input, SKind.media, name: uri.pathSegments.lastOrNull ?? host);
      s.extra['count'] = 1;
      return s;
    }
    if (Fetcher.looksFeed(body)) {
      L.i('DET', 'La URL ya es un feed');
      final isJson = body.trimLeft().startsWith('{');
      final s = await _validate(_mk(input, input, isJson ? SKind.jsonFeed : SKind.rss), 'feed directo');
      if (s != null) return s;
    }

    // 1) Autodescubrimiento <link rel="alternate">
    final links = Fetcher.discoverFeeds(body, uri);
    L.i('DET', 'Autodescubrimiento <link rel=alternate>: ${links.length} feed(s)');
    for (final l in links.take(3)) {
      final s = await _validate(_mk(input, l, SKind.rss), 'autodescubierto');
      if (s != null) return s;
    }

    // 2) Rutas habituales de feed
    final origin = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    final trimmed = input.replaceAll(RegExp(r'/+$'), '');
    final probes = <String>{
      '$trimmed/feed',
      '$origin/feed',
      '$origin/rss',
      '$origin/atom.xml',
      '$origin/feed.xml',
      '$origin/index.xml',
    }.take(6);
    for (final p in probes) {
      final pr = await Net.get(p, tag: 'DET', timeout: 7);
      if (pr != null && pr.ok && Fetcher.looksFeed(pr.text)) {
        final isJson = pr.text.trimLeft().startsWith('{');
        final s = await _validate(_mk(input, p, isJson ? SKind.jsonFeed : SKind.rss), 'ruta común');
        if (s != null) return s;
      }
    }

    // 3) Scraper heurístico de tarjetas repetidas
    final hs = _mk(input, input, SKind.html);
    final items = Fetcher.htmlItems(hs, body, uri);
    L.i('DET', 'Scraper heurístico: ${items.length} items');
    if (items.length >= 3) {
      hs.extra['count'] = items.length;
      hs.lastCount = items.length;
      return hs;
    }

    // 4) Página única con OpenGraph
    final og = Fetcher.ogItem(_mk(input, input, SKind.ogPage), body, uri);
    if (og != null) {
      L.i('DET', 'Página única con OpenGraph (título/imagen)');
      final s = _mk(input, input, SKind.ogPage, name: og.title.length > 40 ? og.title.substring(0, 40) : og.title);
      s.extra['count'] = 1;
      s.lastCount = 1;
      return s;
    }

    // 5) Portal
    return _portal(input, 'sin feed, sin tarjetas repetidas, sin OpenGraph');
  }
}

// ════════════════════════════════════════════════════════════════════
//  PRESETS
// ════════════════════════════════════════════════════════════════════
class Presets {
  static Source _s(String name, String url, String ep, SKind k) =>
      Source(id: 'p_${FeedItem.mkId(k.name, ep).substring(0, 8)}', name: name, url: url, endpoint: ep, kind: k);

  static List<Source> all() {
    final discover = Uri.encodeComponent(
        'at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot');
    return [
      _s('Bluesky · Discover', 'https://bsky.app/profile/bsky.app/feed/whats-hot',
          'https://public.api.bsky.app/xrpc/app.bsky.feed.getFeed?feed=$discover&limit=50', SKind.bluesky),
      _s('Hacker News', 'https://news.ycombinator.com',
          'https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=40', SKind.hn),
      _s('Mastodon · Tendencias', 'https://mastodon.social/explore',
          'https://mastodon.social/api/v1/trends/statuses?limit=40', SKind.mastodon),
      _s('Mastodon · #photography', 'https://mastodon.social/tags/photography',
          'https://mastodon.social/api/v1/timelines/tag/photography?limit=40', SKind.mastodon),
      _s('Lemmy · All', 'https://lemmy.world',
          'https://lemmy.world/api/v3/post/list?type_=All&sort=Hot&limit=40', SKind.lemmy),
    ];
  }
}

// ════════════════════════════════════════════════════════════════════
//  ENGINE (estado + orquestación)
// ════════════════════════════════════════════════════════════════════
class Engine extends ChangeNotifier {
  final List<Source> sources = [];
  List<FeedItem> feed = [];
  final Map<String, FeedItem> library = {};
  final Set<String> seen = {};
  bool busy = false;
  bool offline = false;
  bool exhausted = false;
  int epoch = 0;

  bool wifiCache = true;
  bool autoplay = true;
  bool enrichOg = true;
  List<String> redditFrontends = [
    'redlib.catsarch.com',
    'redlib.baczek.me',
    'redlib.4o1x5.dev',
    'teddit.net',
  ];

  SharedPreferences? _p;
  StreamSubscription? _connSub;
  Timer? _seenTimer;
  DateTime _lastMore = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    _p = p;
    wifiCache = p.getBool('wifiCache') ?? true;
    autoplay = p.getBool('autoplay') ?? true;
    enrichOg = p.getBool('enrichOg') ?? true;
    redditFrontends = p.getStringList('redditFrontends') ?? redditFrontends;
    try {
      final sr = p.getString('sources');
      if (sr != null) {
        for (final e in jsonDecode(sr) as List) {
          sources.add(Source.fromJson(Map<String, dynamic>.from(e as Map)));
        }
      }
      final lr = p.getString('library');
      if (lr != null) {
        for (final e in jsonDecode(lr) as List) {
          final it = FeedItem.fromJson(Map<String, dynamic>.from(e as Map));
          library[it.id] = it;
        }
      }
      seen.addAll(p.getStringList('seen') ?? const <String>[]);
      final snap = p.getString('snapshot');
      if (snap != null) {
        for (final e in jsonDecode(snap) as List) {
          final it = FeedItem.fromJson(Map<String, dynamic>.from(e as Map));
          final l = library[it.id];
          if (l != null) {
            it.liked = l.liked;
            it.inVault = l.inVault;
          }
          feed.add(it);
        }
      }
    } catch (err, st) {
      Log.I.e('ENGINE', 'Error cargando datos guardados: $err\n${_clip(st, 400)}');
    }
    if (sources.isEmpty) {
      sources.addAll(Presets.all());
      await _saveSources();
      Log.I.i('ENGINE', 'Primera ejecución: ${sources.length} fuentes por defecto');
    }
    Log.I.i('ENGINE',
        'Init: ${sources.length} fuentes, ${library.length} guardados/likes, ${feed.length} items en snapshot, ${seen.length} vistos');
    _connSub = Connectivity().onConnectivityChanged.listen((r) {
      Log.I.i('NET', 'Conectividad: ${r.map((e) => e.name).join(',')}');
    });
  }

  // ───── persistencia ─────
  Future<void> _saveSources() async =>
      _p?.setString('sources', jsonEncode(sources.map((s) => s.toJson()).toList()));
  Future<void> _saveLib() async =>
      _p?.setString('library', jsonEncode(library.values.map((i) => i.toJson()).toList()));
  Future<void> _saveSnap() async =>
      _p?.setString('snapshot', jsonEncode(feed.take(150).map((i) => i.toJson()).toList()));
  Future<void> _saveSettings() async {
    await _p?.setBool('wifiCache', wifiCache);
    await _p?.setBool('autoplay', autoplay);
    await _p?.setBool('enrichOg', enrichOg);
    await _p?.setStringList('redditFrontends', redditFrontends);
  }

  void _saveSeenSoon() {
    _seenTimer ??= Timer(const Duration(seconds: 3), () {
      _seenTimer = null;
      if (seen.length > 4000) {
        final keep = seen.toList().skip(1000).toList();
        seen
          ..clear()
          ..addAll(keep);
      }
      _p?.setStringList('seen', seen.toList());
    });
  }

  // ───── fuentes ─────
  Future<String> addFromInput(String raw) async {
    final s = await Detector.detect(raw, redditFrontends: redditFrontends);
    if (s == null) return 'No se pudo detectar nada. Revisa la pestaña Log.';
    if (sources.any((x) => x.endpoint == s.endpoint && x.kind == s.kind)) {
      return 'Ya existe: ${s.name}';
    }
    sources.add(s);
    await _saveSources();
    notifyListeners();
    Log.I.i('ENGINE', 'Fuente añadida: ${s.name} [${s.kind.name}] ${s.endpoint}');
    if (s.kind != SKind.portal) unawaited(refresh());
    if (s.kind == SKind.portal) {
      return 'Sin feed abierto: guardado como PORTAL (ábrelo desde el icono 🧭 del feed).';
    }
    return 'Añadido: ${s.name} · ${s.kind.name} · ${s.extra['count'] ?? 0} items';
  }

  Future<void> addPreset(Source p) async {
    if (sources.any((x) => x.endpoint == p.endpoint)) return;
    sources.add(Source.fromJson(p.toJson()));
    await _saveSources();
    notifyListeners();
    Log.I.i('ENGINE', 'Preset añadido: ${p.name}');
    unawaited(refresh());
  }

  Future<void> toggleSource(Source s, bool v) async {
    s.enabled = v;
    Log.I.i('UI', 'Fuente ${s.name} ${v ? 'activada' : 'desactivada'}');
    await _saveSources();
    notifyListeners();
  }

  Future<void> deleteSource(Source s) async {
    sources.removeWhere((x) => x.id == s.id);
    Log.I.i('UI', 'Fuente eliminada: ${s.name}');
    await _saveSources();
    notifyListeners();
  }

  Future<String> testSource(Source s) async {
    Log.I.i('UI', 'Probando fuente ${s.name}');
    final fr = await Fetcher.fetch(s);
    await _saveSources();
    notifyListeners();
    return '${s.name}: ${fr.items.length} items${s.lastNote.isNotEmpty ? ' (${s.lastNote})' : ''}';
  }

  Future<String> redetect(Source s) async {
    final n = await Detector.detect(s.url, redditFrontends: redditFrontends);
    if (n == null) return 'Re-detección falló (ver Log)';
    final i = sources.indexWhere((x) => x.id == s.id);
    if (i >= 0) {
      n.id = s.id;
      sources[i] = n;
      await _saveSources();
      notifyListeners();
    }
    return 'Re-detectado: ${n.name} [${n.kind.name}]';
  }

  // ───── ajustes ─────
  Future<void> setWifiCache(bool v) async {
    wifiCache = v;
    Log.I.i('UI', 'wifiCache=$v');
    await _saveSettings();
    notifyListeners();
  }

  Future<void> setAutoplay(bool v) async {
    autoplay = v;
    Log.I.i('UI', 'autoplay=$v');
    await _saveSettings();
    notifyListeners();
  }

  Future<void> setEnrich(bool v) async {
    enrichOg = v;
    Log.I.i('UI', 'enrichOg=$v');
    await _saveSettings();
    notifyListeners();
  }

  Future<void> setFrontends(List<String> l) async {
    redditFrontends = l;
    Log.I.i('UI', 'redditFrontends=${l.join(',')}');
    await _saveSettings();
    notifyListeners();
  }

  // ───── feed ─────
  List<FeedItem> _interleave(List<List<FeedItem>> lists) {
    final rnd = Random();
    final qs = lists
        .map((l) => List<FeedItem>.from(l)..shuffle(rnd))
        .where((l) => l.isNotEmpty)
        .toList();
    final out = <FeedItem>[];
    while (qs.isNotEmpty) {
      qs.shuffle(rnd);
      for (final q in qs) {
        out.add(q.removeLast());
      }
      qs.removeWhere((q) => q.isEmpty);
    }
    return out;
  }

  Future<void> refresh({bool append = false}) async {
    if (busy) {
      Log.I.d('ENGINE', 'refresh ignorado (ocupado)');
      return;
    }
    busy = true;
    notifyListeners();
    final sw = Stopwatch()..start();
    try {
      final conn = await Connectivity().checkConnectivity();
      final hasNet = !conn.contains(ConnectivityResult.none);
      final onWifi = conn.contains(ConnectivityResult.wifi) || conn.contains(ConnectivityResult.ethernet);
      Log.I.i('ENGINE', 'refresh(append=$append) red=${conn.map((e) => e.name).join(',')}');
      if (!hasNet) {
        offline = true;
        Log.I.w('ENGINE', 'Sin red: se muestran items con archivo local o guardados');
        return;
      }
      offline = false;
      final active = sources.where((s) => s.enabled && s.kind != SKind.portal).toList();
      if (active.isEmpty) {
        Log.I.w('ENGINE', 'No hay fuentes activas');
      }
      final lists = await Future.wait(active.map((s) async => (await Fetcher.fetch(s)).items));
      final existing = append ? feed.map((e) => e.id).toSet() : <String>{};
      final ids = <String>{};
      var merged = _interleave(lists).where((i) => !existing.contains(i.id) && ids.add(i.id)).toList();
      for (final i in merged) {
        final l = library[i.id];
        if (l != null) {
          i.liked = l.liked;
          i.inVault = l.inVault;
          i.localPath = l.localPath;
        }
      }
      final unseen = merged.where((i) => !seen.contains(i.id)).toList();
      final old = merged.where((i) => seen.contains(i.id)).toList();
      if (append) {
        merged = unseen;
        exhausted = unseen.isEmpty;
        if (exhausted) Log.I.i('ENGINE', 'No hay contenido nuevo para añadir');
        feed = [...feed, ...merged];
      } else {
        exhausted = false;
        merged = unseen.isNotEmpty ? [...unseen, ...old.take(10)] : old;
        feed = merged;
        epoch++;
      }
      Log.I.i('ENGINE',
          'Feed: ${feed.length} items (${merged.length} nuevos, ${unseen.length} sin ver) en ${sw.elapsedMilliseconds}ms');
      await _saveSnap();
      busy = false;
      notifyListeners();
      unawaited(_enrich(merged));
      if (wifiCache && onWifi) unawaited(_cacheThumbs(40));
    } catch (err, st) {
      Log.I.e('ENGINE', 'refresh falló: $err\n${_clip(st, 500)}');
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void loadMore() {
    if (busy || exhausted || offline) return;
    if (DateTime.now().difference(_lastMore).inSeconds < 20) return;
    _lastMore = DateTime.now();
    Log.I.i('ENGINE', 'loadMore (cerca del final)');
    unawaited(refresh(append: true));
  }

  Future<void> _enrich(List<FeedItem> items) async {
    if (!enrichOg) return;
    final todo = items
        .where((i) => i.kind == MK.text && i.thumb.isEmpty && i.url.startsWith('http'))
        .take(14)
        .toList();
    if (todo.isEmpty) return;
    Log.I.i('OG', 'Buscando og:image para ${todo.length} items sin imagen');
    var ok = 0;
    for (var k = 0; k < todo.length; k += 4) {
      final chunk = todo.skip(k).take(4).toList();
      await Future.wait(chunk.map((it) async {
        final img = await Fetcher.ogImage(it.url);
        if (img != null) {
          it.thumb = img;
          it.kind = MK.image;
          ok++;
        }
      }));
      notifyListeners();
    }
    Log.I.i('OG', 'og:image encontrado en $ok/${todo.length}');
  }

  Future<void> _cacheThumbs(int limit) async {
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/feed_cache');
      if (!await dir.exists()) await dir.create(recursive: true);
      var saved = 0;
      for (final it in feed) {
        if (saved >= limit) break;
        if (it.thumb.isEmpty || !it.thumb.startsWith('http')) continue;
        final lp = it.localPath;
        if (lp != null && File(lp).existsSync()) continue;
        final r = await Net.get(it.thumb, timeout: 8, tag: 'CACHE');
        if (r != null && r.ok && r.bytes.length < 4000000) {
          final f = File('${dir.path}/${it.id}.img');
          await f.writeAsBytes(r.bytes);
          it.localPath = f.path;
          saved++;
        }
      }
      Log.I.i('CACHE', 'Caché Wi-Fi: $saved miniaturas nuevas en ${dir.path}');
      await _saveSnap();
      notifyListeners();
    } catch (err) {
      Log.I.e('CACHE', 'Error en caché Wi-Fi: $err');
    }
  }

  // ───── interacciones ─────
  void onView(FeedItem it, int i) {
    if (seen.add(it.id)) _saveSeenSoon();
    Log.I.i('VIEW', '#$i [${it.sourceName}] ${it.kind.name}: ${_clip(it.title, 80)}');
    if (i >= feed.length - 4) loadMore();
  }

  void _sync(FeedItem it) {
    if (it.liked || it.inVault) {
      library[it.id] = it;
    } else {
      library.remove(it.id);
    }
    unawaited(_saveLib());
  }

  Future<void> toggleLike(FeedItem it) async {
    it.liked = !it.liked;
    Log.I.i('UI', '${it.liked ? 'LIKE' : 'UNLIKE'}: ${_clip(it.title, 60)}');
    _sync(it);
    notifyListeners();
  }

  Future<void> toggleVault(FeedItem it) async {
    if (it.inVault) {
      it.inVault = false;
      final lp = it.localPath;
      if (lp != null && lp.contains('/vault/')) {
        try {
          final f = File(lp);
          if (await f.exists()) await f.delete();
        } catch (_) {}
        it.localPath = null;
      }
      Log.I.i('UI', 'Quitado de Bóveda: ${_clip(it.title, 60)}');
    } else {
      try {
        final docs = await getApplicationDocumentsDirectory();
        final dir = Directory('${docs.path}/vault');
        if (!await dir.exists()) await dir.create(recursive: true);
        if (it.thumb.isNotEmpty && it.thumb.startsWith('http')) {
          final r = await Net.get(it.thumb, timeout: 12, tag: 'VAULT');
          if (r != null && r.ok) {
            final f = File('${dir.path}/${it.id}.img');
            await f.writeAsBytes(r.bytes);
            it.localPath = f.path;
          }
        }
      } catch (err) {
        Log.I.e('VAULT', 'Error guardando miniatura: $err');
      }
      it.inVault = true;
      Log.I.i('UI', 'Guardado en Bóveda: ${_clip(it.title, 60)} (local=${it.localPath != null})');
    }
    _sync(it);
    await _saveSnap();
    notifyListeners();
  }

  // ───── copia de seguridad ─────
  String exportJson() => const JsonEncoder.withIndent('  ').convert({
        'v': 3,
        'sources': sources.map((s) => s.toJson()).toList(),
        'library': library.values.map((i) => i.toJson()).toList(),
        'settings': {
          'wifiCache': wifiCache,
          'autoplay': autoplay,
          'enrichOg': enrichOg,
          'redditFrontends': redditFrontends,
        },
      });

  Future<String> importJson(String text) async {
    try {
      final d = jsonDecode(text) as Map;
      var ns = 0;
      var ni = 0;
      for (final e in (d['sources'] as List?) ?? []) {
        final s = Source.fromJson(Map<String, dynamic>.from(e as Map));
        if (!sources.any((x) => x.endpoint == s.endpoint && x.kind == s.kind)) {
          sources.add(s);
          ns++;
        }
      }
      for (final e in (d['library'] as List?) ?? []) {
        final it = FeedItem.fromJson(Map<String, dynamic>.from(e as Map));
        if (!library.containsKey(it.id)) {
          library[it.id] = it;
          ni++;
        }
      }
      final st = d['settings'];
      if (st is Map) {
        wifiCache = st['wifiCache'] != false;
        autoplay = st['autoplay'] != false;
        enrichOg = st['enrichOg'] != false;
        final rf = st['redditFrontends'];
        if (rf is List) redditFrontends = rf.map((x) => x.toString()).toList();
      }
      await _saveSources();
      await _saveLib();
      await _saveSettings();
      notifyListeners();
      Log.I.i('BACKUP', 'Importado: $ns fuentes, $ni items');
      return 'Importado: $ns fuentes nuevas, $ni items nuevos';
    } catch (err) {
      Log.I.e('BACKUP', 'Importación falló: $err');
      return 'JSON inválido: $err';
    }
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _seenTimer?.cancel();
    super.dispose();
  }
}

// ════════════════════════════════════════════════════════════════════
//  APP
// ════════════════════════════════════════════════════════════════════
Future<void> main() async {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    await Log.I.init();
    FlutterError.onError = (d) {
      Log.I.e('FLUTTER', '${d.exceptionAsString()}\n${_clip(d.stack, 500)}');
    };
    PlatformDispatcher.instance.onError = (err, st) {
      Log.I.e('PLATFORM', '$err\n${_clip(st, 500)}');
      return true;
    };
    final engine = Engine();
    await engine.init();
    // Abyssal Engine (núcleo nuevo): sus logs también salen en la pestaña Log.
    final host = await EngineHost.create(forwardLog: (lv, tag, msg) {
      switch (lv) {
        case LogLevel.debug:
          Log.I.d(tag, msg);
        case LogLevel.info:
          Log.I.i(tag, msg);
        case LogLevel.warn:
          Log.I.w(tag, msg);
        case LogLevel.error:
          Log.I.e(tag, msg);
      }
    });
    runApp(AbyssalApp(engine: engine, host: host));
  }, (err, st) {
    Log.I.e('ZONE', '$err\n${_clip(st, 500)}');
  });
}

class AbyssalApp extends StatelessWidget {
  final Engine engine;
  final EngineHost host;
  const AbyssalApp({super.key, required this.engine, required this.host});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Abyssal',
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF090A0F),
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6C5CE7), brightness: Brightness.dark),
      ),
      home: Shell(engine: engine, host: host),
    );
  }
}

class Shell extends StatefulWidget {
  final Engine engine;
  final EngineHost host;
  const Shell({super.key, required this.engine, required this.host});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    Log.I.i('APP', 'lifecycle: ${state.name}');
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.engine;
    return Scaffold(
      body: ListenableBuilder(
        listenable: e,
        builder: (ctx, _) => IndexedStack(
          index: tab,
          children: [
            FeedScreen(host: widget.host),
            LibraryView(e: e),
            SourcesView(e: e),
            LogView(active: tab == 3),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        height: 58,
        selectedIndex: tab,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
        onDestinationSelected: (i) {
          const names = ['Para ti', 'Guardado', 'Fuentes', 'Log'];
          Log.I.i('UI', 'Pestaña → ${names[i]}');
          setState(() => tab = i);
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.play_circle_outline), selectedIcon: Icon(Icons.play_circle_fill), label: 'Para ti'),
          NavigationDestination(icon: Icon(Icons.bookmarks_outlined), selectedIcon: Icon(Icons.bookmarks), label: 'Guardado'),
          NavigationDestination(icon: Icon(Icons.hub_outlined), selectedIcon: Icon(Icons.hub), label: 'Fuentes'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Log'),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════
//  FYP (scroll vertical a pantalla completa, sin contenedores)
// ════════════════════════════════════════════════════════════════════
class FypView extends StatefulWidget {
  final Engine e;
  final bool active;
  const FypView({super.key, required this.e, required this.active});

  @override
  State<FypView> createState() => _FypViewState();
}

class _FypViewState extends State<FypView> {
  final PageController _pc = PageController();
  int _i = 0;
  int _epoch = -1;

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  void _viewFirst() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.e.feed.isNotEmpty) widget.e.onView(widget.e.feed.first, 0);
    });
  }

  void _portals(BuildContext context) {
    final e = widget.e;
    final defaults = <List<String>>[
      ['TikTok · Para ti', 'https://www.tiktok.com/foryou'],
      ['YouTube', 'https://m.youtube.com'],
      ['Reddit', 'https://www.reddit.com'],
      ['Instagram', 'https://www.instagram.com'],
      ['X / Twitter', 'https://x.com'],
    ];
    final mine = e.sources.where((s) => s.kind == SKind.portal).toList();
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('Portales con sesión (WebView)', style: TextStyle(fontWeight: FontWeight.bold))),
          for (final d in defaults)
            ListTile(
              leading: const Icon(Icons.open_in_browser),
              title: Text(d[0]),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PortalScreen(url: d[1], title: d[0])));
              },
            ),
          for (final s in mine)
            ListTile(
              leading: const Icon(Icons.bookmark_added),
              title: Text(s.name),
              subtitle: Text(s.url, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PortalScreen(url: s.url, title: s.name)));
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.e;
    if (_epoch != e.epoch) {
      _epoch = e.epoch;
      _i = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_pc.hasClients) _pc.jumpToPage(0);
      });
      _viewFirst();
    }
    return Stack(
      children: [
        Positioned.fill(
          child: e.feed.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (e.busy) const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(
                          e.busy
                              ? 'Cargando fuentes…'
                              : (e.offline ? 'Sin red y sin contenido guardado.' : 'Feed vacío. Añade fuentes en la pestaña Fuentes o mira el Log.'),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                )
              : PageView.builder(
                  controller: _pc,
                  scrollDirection: Axis.vertical,
                  itemCount: e.feed.length,
                  onPageChanged: (i) {
                    setState(() => _i = i);
                    if (i < e.feed.length) e.onView(e.feed[i], i);
                  },
                  itemBuilder: (ctx, i) {
                    final it = e.feed[i];
                    return FeedPage(key: ValueKey(it.id), item: it, active: widget.active && i == _i, e: e);
                  },
                ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xAA000000), Color(0x00000000)],
                ),
              ),
              child: Row(
                children: [
                  const Text('ABYSSAL', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 3, fontSize: 14)),
                  if (e.offline)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: Text('OFFLINE', style: TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  const Spacer(),
                  if (e.busy)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    onPressed: () {
                      Log.I.i('UI', 'Refrescar feed');
                      e.refresh();
                    },
                  ),
                  IconButton(icon: const Icon(Icons.explore_outlined), onPressed: () => _portals(context)),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class NetImg extends StatelessWidget {
  final FeedItem item;
  final BoxFit fit;
  const NetImg(this.item, this.fit, {super.key});

  @override
  Widget build(BuildContext context) {
    final lp = item.localPath;
    if (lp != null && File(lp).existsSync()) {
      return Image.file(File(lp), fit: fit, width: double.infinity, height: double.infinity,
          errorBuilder: (_, __, ___) => const SizedBox.shrink());
    }
    if (item.thumb.isEmpty) return const SizedBox.shrink();
    return Image.network(
      item.thumb,
      fit: fit,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image, color: Colors.white24, size: 64)),
      loadingBuilder: (c, child, prog) =>
          prog == null ? child : const Center(child: CircularProgressIndicator(strokeWidth: 2)),
    );
  }
}

class FeedPage extends StatelessWidget {
  final FeedItem item;
  final bool active;
  final Engine e;
  const FeedPage({super.key, required this.item, required this.active, required this.e});

  Widget _media() {
    switch (item.kind) {
      case MK.video:
        return VideoSlide(item: item, active: active, autoplay: e.autoplay);
      case MK.youtube:
      case MK.tiktok:
        return EmbedSlide(item: item, active: active);
      case MK.image:
        return Stack(
          fit: StackFit.expand,
          children: [
            ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: Opacity(opacity: 0.55, child: NetImg(item, BoxFit.cover)),
            ),
            NetImg(item, BoxFit.contain),
          ],
        );
      case MK.text:
        final hue = (item.id.hashCode.abs() % 360).toDouble();
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                HSLColor.fromAHSL(1, hue, 0.55, 0.20).toColor(),
                HSLColor.fromAHSL(1, (hue + 40) % 360, 0.6, 0.07).toColor(),
              ],
            ),
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.fromLTRB(26, 90, 26, 150),
          child: Text(
            item.title,
            maxLines: 12,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w700, height: 1.25),
          ),
        );
    }
  }

  Widget _btn(IconData icon, String label, VoidCallback onTap, {Color color = Colors.white}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 31, shadows: const [Shadow(blurRadius: 8, color: Colors.black)]),
            const SizedBox(height: 2),
            Text(label,
                style: const TextStyle(fontSize: 11, color: Colors.white, shadows: [Shadow(blurRadius: 8, color: Colors.black)])),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final domain = Uri.tryParse(item.url)?.host ?? '';
    return Stack(
      fit: StackFit.expand,
      children: [
        _media(),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 240,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Color(0xDD000000), Color(0x00000000)],
                ),
              ),
            ),
          ),
        ),
        if (item.kind != MK.text)
          Positioned(
            left: 14,
            right: 78,
            bottom: 16,
            child: IgnorePointer(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.author.isEmpty ? item.sourceName : '${item.author} · ${item.sourceName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white70),
                  ),
                  const SizedBox(height: 4),
                  Text(item.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, height: 1.25, shadows: [Shadow(blurRadius: 6, color: Colors.black)])),
                  const SizedBox(height: 4),
                  Text(domain, style: const TextStyle(fontSize: 11, color: Colors.white54)),
                ],
              ),
            ),
          )
        else
          Positioned(
            left: 14,
            right: 78,
            bottom: 16,
            child: IgnorePointer(
              child: Text(
                '${item.author.isEmpty ? '' : '${item.author} · '}${item.sourceName}\n$domain',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
            ),
          ),
        Positioned(
          right: 10,
          bottom: 14,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _btn(item.liked ? Icons.favorite : Icons.favorite_border, 'Like', () => e.toggleLike(item),
                  color: item.liked ? Colors.redAccent : Colors.white),
              _btn(item.inVault ? Icons.bookmark : Icons.bookmark_border, 'Guardar', () => e.toggleVault(item),
                  color: item.inVault ? Colors.amber : Colors.white),
              _btn(Icons.open_in_new, 'Abrir', () {
                Log.I.i('UI', 'Abrir en portal: ${item.url}');
                Navigator.push(context,
                    MaterialPageRoute<void>(builder: (_) => PortalScreen(url: item.url, title: item.sourceName)));
              }),
              _btn(Icons.link, 'Copiar', () {
                Clipboard.setData(ClipboardData(text: item.url));
                Log.I.i('UI', 'Enlace copiado: ${item.url}');
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('Enlace copiado'), duration: Duration(seconds: 1)));
              }),
            ],
          ),
        ),
      ],
    );
  }
}

// ───── Vídeo directo (mp4 / HLS) ─────
class VideoSlide extends StatefulWidget {
  final FeedItem item;
  final bool active;
  final bool autoplay;
  const VideoSlide({super.key, required this.item, required this.active, required this.autoplay});

  @override
  State<VideoSlide> createState() => _VideoSlideState();
}

class _VideoSlideState extends State<VideoSlide> {
  VideoPlayerController? _c;
  bool _err = false;
  bool _muted = true;

  @override
  void initState() {
    super.initState();
    if (widget.active && widget.autoplay) _start();
  }

  @override
  void didUpdateWidget(VideoSlide old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active && widget.autoplay) {
      _start();
    } else if (!widget.active && old.active) {
      _stop();
    }
  }

  Future<void> _start() async {
    if (_c != null) return;
    final c = VideoPlayerController.networkUrl(Uri.parse(widget.item.media));
    _c = c;
    try {
      await c.initialize();
      if (!mounted || _c != c) return;
      await c.setLooping(true);
      await c.setVolume(_muted ? 0 : 1);
      await c.play();
      Log.I.i('VIDEO', 'reproduciendo ${_short(widget.item.media)}');
      setState(() {});
    } catch (err) {
      Log.I.e('VIDEO', 'fallo ${_short(widget.item.media)}: $err');
      if (mounted && _c == c) setState(() => _err = true);
    }
  }

  void _stop() {
    final c = _c;
    _c = null;
    c?.dispose();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final ready = c != null && c.value.isInitialized;
    return Stack(
      fit: StackFit.expand,
      children: [
        NetImg(widget.item, BoxFit.contain),
        if (ready) Center(child: AspectRatio(aspectRatio: c!.value.aspectRatio, child: VideoPlayer(c))),
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            if (c == null) {
              _start();
              return;
            }
            if (!ready) return;
            if (c.value.isPlaying) {
              c.pause();
            } else {
              c.play();
            }
            setState(() {});
          },
        ),
        if (!ready && !_err && widget.active && widget.autoplay) const Center(child: CircularProgressIndicator()),
        if (!ready && !_err && (!widget.active || !widget.autoplay))
          const Center(child: Icon(Icons.play_circle_fill, size: 72, color: Colors.white70)),
        if (_err)
          const Center(child: Text('Vídeo no disponible (ver Log)', style: TextStyle(color: Colors.white70))),
        if (ready && !c!.value.isPlaying)
          const Center(child: Icon(Icons.pause_circle_filled, size: 72, color: Colors.white54)),
        Positioned(
          top: 92,
          right: 8,
          child: IconButton(
            icon: Icon(_muted ? Icons.volume_off : Icons.volume_up, color: Colors.white),
            onPressed: () {
              setState(() => _muted = !_muted);
              c?.setVolume(_muted ? 0 : 1);
              Log.I.i('UI', _muted ? 'Silenciado' : 'Sonido activado');
            },
          ),
        ),
      ],
    );
  }
}

// ───── Embeds (YouTube / TikTok) en WebView, solo en la página activa ─────
class EmbedSlide extends StatefulWidget {
  final FeedItem item;
  final bool active;
  const EmbedSlide({super.key, required this.item, required this.active});

  @override
  State<EmbedSlide> createState() => _EmbedSlideState();
}

class _EmbedSlideState extends State<EmbedSlide> {
  WebViewController? _wc;

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(EmbedSlide old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _start();
    } else if (!widget.active && old.active) {
      setState(() => _wc = null);
    }
  }

  String _html() {
    final id = widget.item.media;
    final String src;
    if (widget.item.kind == MK.youtube) {
      src = 'https://www.youtube.com/embed/$id?autoplay=1&playsinline=1&rel=0&loop=1&playlist=$id&modestbranding=1';
    } else {
      src = 'https://www.tiktok.com/player/v1/$id?autoplay=1&loop=1&description=1&music_info=1';
    }
    return '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta name="referrer" content="strict-origin-when-cross-origin">'
        '<style>html,body{margin:0;height:100%;background:#000;overflow:hidden}'
        'iframe{position:absolute;top:0;left:0;width:100%;height:100%;border:0}</style></head><body>'
        '<iframe src="$src" referrerpolicy="strict-origin-when-cross-origin" '
        'allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>';
  }

  void _start() {
    final base = widget.item.kind == MK.youtube ? 'https://www.youtube.com' : 'https://www.tiktok.com';
    final wc = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (u) => Log.I.d('EMBED', 'cargado ${_short(u)}'),
        onWebResourceError: (er) => Log.I.w('EMBED', 'error ${er.errorCode} ${er.description}'),
      ));
    final p = wc.platform;
    if (p is AndroidWebViewController) {
      p.setMediaPlaybackRequiresUserGesture(false);
    }
    wc.loadHtmlString(_html(), baseUrl: base);
    Log.I.i('EMBED', 'abriendo ${widget.item.kind.name} ${widget.item.media}');
    setState(() => _wc = wc);
  }

  @override
  Widget build(BuildContext context) {
    final wc = _wc;
    return Stack(
      fit: StackFit.expand,
      children: [
        NetImg(widget.item, BoxFit.contain),
        if (wc != null) WebViewWidget(controller: wc),
        if (wc == null) const Center(child: Icon(Icons.play_circle_fill, size: 72, color: Colors.white70)),
      ],
    );
  }
}

// ════════════════════════════════════════════════════════════════════
//  PORTAL (WebView con sesión persistente)
// ════════════════════════════════════════════════════════════════════
class PortalScreen extends StatefulWidget {
  final String url;
  final String title;
  const PortalScreen({super.key, required this.url, required this.title});

  @override
  State<PortalScreen> createState() => _PortalScreenState();
}

class _PortalScreenState extends State<PortalScreen> {
  late final WebViewController _c;
  int _progress = 0;
  String _cur = '';

  @override
  void initState() {
    super.initState();
    _cur = widget.url;
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(Net.ua)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        onPageStarted: (u) {
          _cur = u;
          Log.I.i('PORTAL', 'inicio ${_short(u)}');
        },
        onPageFinished: (u) => Log.I.i('PORTAL', 'fin ${_short(u)}'),
        onWebResourceError: (er) => Log.I.w('PORTAL', 'error ${er.errorCode} ${er.description}'),
        onNavigationRequest: (r) {
          if (!r.url.startsWith('http')) {
            Log.I.w('PORTAL', 'esquema bloqueado: ${_short(r.url)}');
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
      ))
      ..loadRequest(Uri.parse(widget.url));
    final p = _c.platform;
    if (p is AndroidWebViewController) {
      p.setMediaPlaybackRequiresUserGesture(false);
    }
    Log.I.i('PORTAL', 'abierto ${widget.url}');
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _c.canGoBack()) {
          await _c.goBack();
        } else if (context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(icon: const Icon(Icons.refresh), onPressed: () => _c.reload()),
            IconButton(
              icon: const Icon(Icons.open_in_browser),
              onPressed: () async {
                Log.I.i('UI', 'Abrir en navegador externo: $_cur');
                await launchUrl(Uri.parse(_cur), mode: LaunchMode.externalApplication);
              },
            ),
          ],
        ),
        body: Column(
          children: [
            if (_progress < 100) LinearProgressIndicator(value: _progress / 100, minHeight: 2),
            Expanded(child: WebViewWidget(controller: _c)),
          ],
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════
//  GUARDADO (bóveda + me gusta)
// ════════════════════════════════════════════════════════════════════
class LibraryView extends StatelessWidget {
  final Engine e;
  const LibraryView({super.key, required this.e});

  Widget _tile(BuildContext context, FeedItem it) {
    final lp = it.localPath;
    final hasLocal = lp != null && File(lp).existsSync();
    return ListTile(
      leading: SizedBox(
        width: 54,
        height: 54,
        child: hasLocal
            ? Image.file(File(lp!), fit: BoxFit.cover)
            : (it.thumb.isNotEmpty
                ? Image.network(it.thumb, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image))
                : const Icon(Icons.article)),
      ),
      title: Text(it.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text('${it.sourceName}${hasLocal ? ' · offline' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (it.liked) const Icon(Icons.favorite, size: 16, color: Colors.redAccent),
          if (it.inVault) const Icon(Icons.bookmark, size: 16, color: Colors.amber),
        ],
      ),
      onTap: () => Navigator.push(
          context, MaterialPageRoute<void>(builder: (_) => PortalScreen(url: it.url, title: it.sourceName))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final saved = e.library.values.where((i) => i.inVault).toList();
    final liked = e.library.values.where((i) => i.liked && !i.inVault).toList();
    return SafeArea(
      child: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Text('Bóveda offline', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          if (saved.isEmpty) const ListTile(title: Text('Nada guardado todavía. Usa 🔖 en el feed.')),
          for (final it in saved) _tile(context, it),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 18, 16, 6),
            child: Text('Me gusta', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          if (liked.isEmpty) const ListTile(title: Text('Sin likes.')),
          for (final it in liked) _tile(context, it),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════
//  FUENTES + AJUSTES
// ════════════════════════════════════════════════════════════════════
class SourcesView extends StatelessWidget {
  final Engine e;
  const SourcesView({super.key, required this.e});

  IconData _icon(SKind k) {
    switch (k) {
      case SKind.rss:
        return Icons.rss_feed;
      case SKind.jsonFeed:
        return Icons.data_object;
      case SKind.bluesky:
        return Icons.cloud;
      case SKind.mastodon:
        return Icons.alternate_email;
      case SKind.lemmy:
        return Icons.forum;
      case SKind.hn:
        return Icons.newspaper;
      case SKind.ytVideo:
        return Icons.smart_display;
      case SKind.tiktokVideo:
        return Icons.music_video;
      case SKind.html:
        return Icons.language;
      case SKind.redditFe:
        return Icons.chat_bubble;
      case SKind.ogPage:
        return Icons.article;
      case SKind.media:
        return Icons.image;
      case SKind.portal:
        return Icons.open_in_browser;
    }
  }

  Future<void> _add(BuildContext context) async {
    final ctrl = TextEditingController();
    final m = ScaffoldMessenger.of(context);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pegar enlace'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'canal de YouTube, @usuario, r/sub, web…',
              ),
            ),
            TextButton.icon(
              icon: const Icon(Icons.paste),
              label: const Text('Pegar del portapapeles'),
              onPressed: () async {
                final d = await Clipboard.getData('text/plain');
                if (d?.text != null) ctrl.text = d!.text!.trim();
              },
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Detectar')),
        ],
      ),
    );
    if (go != true || ctrl.text.trim().isEmpty) return;
    m.showSnackBar(const SnackBar(content: Text('Detectando… (mira el Log)'), duration: Duration(seconds: 40)));
    final msg = await e.addFromInput(ctrl.text);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 5)));
  }

  Future<void> _frontends(BuildContext context) async {
    final ctrl = TextEditingController(text: e.redditFrontends.join('\n'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Frontends de Reddit'),
        content: TextField(controller: ctrl, maxLines: 6, decoration: const InputDecoration(hintText: 'uno por línea')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
        ],
      ),
    );
    if (ok == true) {
      await e.setFrontends(ctrl.text
          .split('\n')
          .map((x) => x.trim().replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), ''))
          .where((x) => x.isNotEmpty)
          .toList());
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = ScaffoldMessenger.of(context);
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _add(context),
                  icon: const Icon(Icons.add_link),
                  label: const Text('Pegar enlace (autodetecta)'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              for (final p in Presets.all())
                ActionChip(
                  avatar: Icon(_icon(p.kind), size: 16),
                  label: Text(p.name, style: const TextStyle(fontSize: 12)),
                  onPressed: () => e.addPreset(p),
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (final s in e.sources)
            Card(
              margin: const EdgeInsets.only(top: 6),
              child: ListTile(
                leading: Icon(_icon(s.kind)),
                title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                isThreeLine: true,
                subtitle: Text(
                  '${s.kind.name} · ${s.lastCount >= 0 ? '${s.lastCount} items' : 'sin probar'}'
                  '${s.lastNote.isNotEmpty ? ' · ${s.lastNote}' : ''}\n${s.endpoint}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(value: s.enabled, onChanged: (v) => e.toggleSource(s, v)),
                    PopupMenuButton<String>(
                      onSelected: (v) async {
                        if (v == 'portal') {
                          Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PortalScreen(url: s.url, title: s.name)));
                        } else if (v == 'test') {
                          m.showSnackBar(SnackBar(content: Text(await e.testSource(s))));
                        } else if (v == 'redetect') {
                          m.showSnackBar(SnackBar(content: Text(await e.redetect(s))));
                        } else if (v == 'delete') {
                          await e.deleteSource(s);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'test', child: Text('Probar ahora')),
                        PopupMenuItem(value: 'redetect', child: Text('Re-detectar')),
                        PopupMenuItem(value: 'portal', child: Text('Abrir en portal')),
                        PopupMenuItem(value: 'delete', child: Text('Eliminar')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          const Divider(height: 28),
          SwitchListTile(
            title: const Text('Caché automática en Wi-Fi'),
            value: e.wifiCache,
            onChanged: e.setWifiCache,
          ),
          SwitchListTile(
            title: const Text('Autoplay de vídeos'),
            value: e.autoplay,
            onChanged: e.setAutoplay,
          ),
          SwitchListTile(
            title: const Text('Buscar og:image para items sin imagen'),
            value: e.enrichOg,
            onChanged: e.setEnrich,
          ),
          ListTile(
            title: const Text('Frontends de Reddit (Redlib/Teddit)'),
            subtitle: Text(e.redditFrontends.join(', '), maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: const Icon(Icons.edit),
            onTap: () => _frontends(context),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    final txt = e.exportJson();
                    await Clipboard.setData(ClipboardData(text: txt));
                    try {
                      final d = await getApplicationDocumentsDirectory();
                      final f = File('${d.path}/abyssal_backup_${DateTime.now().millisecondsSinceEpoch}.json');
                      await f.writeAsString(txt);
                      Log.I.i('BACKUP', 'Exportado a ${f.path} y copiado al portapapeles');
                    } catch (err) {
                      Log.I.e('BACKUP', 'No se pudo escribir archivo: $err');
                    }
                    m.showSnackBar(const SnackBar(content: Text('Backup copiado al portapapeles')));
                  },
                  child: const Text('Exportar'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
                    final path = res?.files.single.path;
                    if (path == null) return;
                    final msg = await e.importJson(await File(path).readAsString());
                    m.showSnackBar(SnackBar(content: Text(msg)));
                  },
                  child: const Text('Importar archivo'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    final d = await Clipboard.getData('text/plain');
                    final msg = await e.importJson(d?.text ?? '');
                    m.showSnackBar(SnackBar(content: Text(msg)));
                  },
                  child: const Text('Importar pegado'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════
//  LOG (menú con TODO)
// ════════════════════════════════════════════════════════════════════
class LogView extends StatefulWidget {
  final bool active;
  const LogView({super.key, required this.active});

  @override
  State<LogView> createState() => _LogViewState();
}

class _LogViewState extends State<LogView> {
  Lv _min = Lv.debug;
  String _cat = 'ALL';
  String _q = '';

  Color _color(Lv l) {
    switch (l) {
      case Lv.debug:
        return Colors.grey;
      case Lv.info:
        return Colors.greenAccent;
      case Lv.warn:
        return Colors.amber;
      case Lv.error:
        return Colors.redAccent;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Log.I,
      builder: (ctx, _) {
        final all = Log.I.entries;
        final cats = <String>{'ALL', ...all.map((x) => x.cat)}.toList()..sort();
        final q = _q.toLowerCase();
        final list = all
            .where((x) =>
                x.lv.index >= _min.index &&
                (_cat == 'ALL' || x.cat == _cat) &&
                (q.isEmpty || x.msg.toLowerCase().contains(q)))
            .toList()
            .reversed
            .toList();
        return SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        decoration: const InputDecoration(
                          isDense: true,
                          prefixIcon: Icon(Icons.search, size: 18),
                          hintText: 'Buscar en el log…',
                        ),
                        onChanged: (v) => setState(() => _q = v),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy_all),
                      tooltip: 'Copiar lo filtrado',
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: Log.I.dump(list.reversed)));
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx)
                              .showSnackBar(SnackBar(content: Text('${list.length} líneas copiadas')));
                        }
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_sweep),
                      tooltip: 'Vaciar',
                      onPressed: () => Log.I.clear(),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 42,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  children: [
                    for (final l in Lv.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text('≥ ${l.name}', style: const TextStyle(fontSize: 11)),
                          selected: _min == l,
                          onSelected: (_) => setState(() => _min = l),
                        ),
                      ),
                    const VerticalDivider(width: 12),
                    for (final c in cats)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: FilterChip(
                          label: Text(c, style: const TextStyle(fontSize: 11)),
                          selected: _cat == c,
                          onSelected: (_) => setState(() => _cat = c),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('${list.length} / ${all.length} líneas · toca una para copiarla',
                      style: const TextStyle(fontSize: 10, color: Colors.white38)),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final x = list[i];
                    return InkWell(
                      onTap: () => Clipboard.setData(ClipboardData(text: x.line)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                        child: Text(x.line,
                            style: TextStyle(fontFamily: 'monospace', fontSize: 10.5, color: _color(x.lv))),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
