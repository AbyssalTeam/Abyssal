// Esta version fue optimizada en exclusiva por: Gemini AI
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart' as xml;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

void main() {
  runApp(const AbyssalApp());
}

enum SourceType { redditJson, youtubeRss, htmlAuto, webPlatform }

class CustomSource {
  final String id;
  final String name;
  final String platformKey;
  final String baseUrl;
  final String feedEndpoint;
  final SourceType type;
  final String itemSelector;
  final String titleSelector;
  final String thumbSelector;
  final String linkSelector;
  bool enabled;
  bool isLoggedIn;

  CustomSource({
    required this.id,
    required this.name,
    this.platformKey = 'custom',
    required this.baseUrl,
    required this.feedEndpoint,
    this.type = SourceType.htmlAuto,
    this.itemSelector = 'article, .post, .item, .video-card, .thumb-block, .gallery-item, .card, li',
    this.titleSelector = 'h1, h2, h3, h4, .title, a[title]',
    this.thumbSelector = 'img',
    this.linkSelector = 'a[href]',
    this.enabled = true,
    this.isLoggedIn = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'platformKey': platformKey,
        'baseUrl': baseUrl,
        'feedEndpoint': feedEndpoint,
        'type': type.name,
        'itemSelector': itemSelector,
        'titleSelector': titleSelector,
        'thumbSelector': thumbSelector,
        'linkSelector': linkSelector,
        'enabled': enabled,
        'isLoggedIn': isLoggedIn,
      };

  factory CustomSource.fromJson(Map<String, dynamic> j) => CustomSource(
        id: j['id'] ?? '',
        name: j['name'] ?? 'Fuente',
        platformKey: j['platformKey'] ?? 'custom',
        baseUrl: j['baseUrl'] ?? '',
        feedEndpoint: j['feedEndpoint'] ?? '/',
        type: SourceType.values.firstWhere(
          (e) => e.name == j['type'],
          orElse: () => SourceType.htmlAuto,
        ),
        itemSelector: j['itemSelector'] ?? 'article, .post, .item',
        titleSelector: j['titleSelector'] ?? 'h2, h3, a',
        thumbSelector: j['thumbSelector'] ?? 'img',
        linkSelector: j['linkSelector'] ?? 'a',
        enabled: j['enabled'] ?? true,
        isLoggedIn: j['isLoggedIn'] ?? false,
      );
}

class FeedItem {
  final String id;
  final String sourceName;
  final String platformKey;
  final String title;
  final String thumbnailUrl;
  final String contentUrl;
  final bool isDirectStreamCard;
  String? localPath;
  bool inVault;
  bool isLiked;
  bool isShared;
  List<String> comments;

  FeedItem({
    required this.id,
    required this.sourceName,
    this.platformKey = 'custom',
    required this.title,
    required this.thumbnailUrl,
    required this.contentUrl,
    this.isDirectStreamCard = false,
    this.localPath,
    this.inVault = false,
    this.isLiked = false,
    this.isShared = false,
    List<String>? comments,
  }) : comments = comments ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceName': sourceName,
        'platformKey': platformKey,
        'title': title,
        'thumbnailUrl': thumbnailUrl,
        'contentUrl': contentUrl,
        'isDirectStreamCard': isDirectStreamCard,
        'localPath': localPath,
        'inVault': inVault,
        'isLiked': isLiked,
        'isShared': isShared,
        'comments': comments,
      };

  factory FeedItem.fromJson(Map<String, dynamic> j) => FeedItem(
        id: j['id'] ?? '',
        sourceName: j['sourceName'] ?? '',
        platformKey: j['platformKey'] ?? 'custom',
        title: j['title'] ?? '',
        thumbnailUrl: j['thumbnailUrl'] ?? '',
        contentUrl: j['contentUrl'] ?? '',
        isDirectStreamCard: j['isDirectStreamCard'] ?? false,
        localPath: j['localPath'],
        inVault: j['inVault'] ?? false,
        isLiked: j['isLiked'] ?? false,
        isShared: j['isShared'] ?? false,
        comments: List<String>.from(j['comments'] ?? []),
      );
}

class AbyssalApp extends StatefulWidget {
  const AbyssalApp({super.key});

  @override
  State<AbyssalApp> createState() => _AbyssalAppState();
}

class _AbyssalAppState extends State<AbyssalApp> {
  int gridColumns = 1;
  bool blurThumbnails = false;
  bool autoCacheOnWifi = true;
  int maxWifiPreload = 15;

  List<CustomSource> sources = [
    CustomSource(
      id: 'preset_tiktok_fyp',
      name: 'TikTok Para Ti',
      platformKey: 'tiktok',
      baseUrl: 'https://www.tiktok.com',
      feedEndpoint: '/foryou',
      type: SourceType.webPlatform,
    ),
    CustomSource(
      id: 'preset_reddit_popular',
      name: 'Reddit Popular',
      platformKey: 'reddit',
      baseUrl: 'https://www.reddit.com',
      feedEndpoint: '/r/popular.json',
      type: SourceType.redditJson,
    ),
  ];

  List<FeedItem> feedItems = [];
  bool loading = false;
  String statusMessage = 'Listo';

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      gridColumns = prefs.getInt('gridColumns') ?? 1;
      blurThumbnails = prefs.getBool('blurThumbnails') ?? false;
      autoCacheOnWifi = prefs.getBool('autoCacheOnWifi') ?? true;
      maxWifiPreload = prefs.getInt('maxWifiPreload') ?? 15;
      final savedSources = prefs.getString('sources');
      if (savedSources != null) {
        final list = jsonDecode(savedSources) as List;
        sources = list.map((e) => CustomSource.fromJson(e)).toList();
      }
      final savedItems = prefs.getString('feedItems');
      if (savedItems != null) {
        final list = jsonDecode(savedItems) as List;
        feedItems = list.map((e) => FeedItem.fromJson(e)).toList();
      }
    });
    await refreshFeed();
  }

  Future<void> _savePreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('gridColumns', gridColumns);
    await prefs.setBool('blurThumbnails', blurThumbnails);
    await prefs.setBool('autoCacheOnWifi', autoCacheOnWifi);
    await prefs.setInt('maxWifiPreload', maxWifiPreload);
    await prefs.setString('sources', jsonEncode(sources.map((s) => s.toJson()).toList()));
    await prefs.setString('feedItems', jsonEncode(feedItems.map((i) => i.toJson()).toList()));
  }

  static CustomSource smartDetectSource(String rawUrl, {String? customName}) {
    var clean = rawUrl.trim();
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      clean = 'https://$clean';
    }
    final uri = Uri.parse(clean);
    final host = uri.host.toLowerCase();
    final base = '${uri.scheme}://${uri.host}';
    final path = uri.path.isEmpty ? '/' : uri.path;

    if (host.contains('reddit.com')) {
      final jsonPath = path.endsWith('.json')
          ? path
          : (path == '/' ? '/r/popular.json' : '${path.replaceAll(RegExp(r'/$'), '')}.json');
      return CustomSource(
        id: 'src_${DateTime.now().millisecondsSinceEpoch}',
        name: customName?.isNotEmpty == true ? customName! : 'Reddit (${path == '/' ? 'Popular' : path})',
        platformKey: 'reddit',
        baseUrl: 'https://www.reddit.com',
        feedEndpoint: jsonPath,
        type: SourceType.redditJson,
      );
    }

    if (host.contains('youtube.com') || host.contains('youtu.be')) {
      if (path.contains('/feeds/videos.xml')) {
        return CustomSource(
          id: 'src_${DateTime.now().millisecondsSinceEpoch}',
          name: customName?.isNotEmpty == true ? customName! : 'YouTube RSS',
          platformKey: 'youtube',
          baseUrl: 'https://www.youtube.com',
          feedEndpoint: '$path${uri.hasQuery ? '?${uri.query}' : ''}',
          type: SourceType.youtubeRss,
        );
      }
      if (path.startsWith('/channel/')) {
        final channelId = path.split('/channel/').last.split('/').first;
        return CustomSource(
          id: 'src_${DateTime.now().millisecondsSinceEpoch}',
          name: customName?.isNotEmpty == true ? customName! : 'YouTube ($channelId)',
          platformKey: 'youtube',
          baseUrl: 'https://www.youtube.com',
          feedEndpoint: '/feeds/videos.xml?channel_id=$channelId',
          type: SourceType.youtubeRss,
        );
      }
      return CustomSource(
        id: 'src_${DateTime.now().millisecondsSinceEpoch}',
        name: customName?.isNotEmpty == true ? customName! : 'YouTube',
        platformKey: 'youtube',
        baseUrl: 'https://www.youtube.com',
        feedEndpoint: path,
        type: SourceType.webPlatform,
      );
    }

    if (host.contains('tiktok.com')) {
      return CustomSource(
        id: 'src_${DateTime.now().millisecondsSinceEpoch}',
        name: customName?.isNotEmpty == true ? customName! : 'TikTok Para Ti',
        platformKey: 'tiktok',
        baseUrl: 'https://www.tiktok.com',
        feedEndpoint: path == '/' ? '/foryou' : path,
        type: SourceType.webPlatform,
      );
    }
    if (host.contains('instagram.com')) {
      return CustomSource(
        id: 'src_${DateTime.now().millisecondsSinceEpoch}',
        name: customName?.isNotEmpty == true ? customName! : 'Instagram',
        platformKey: 'instagram',
        baseUrl: 'https://www.instagram.com',
        feedEndpoint: path,
        type: SourceType.webPlatform,
      );
    }
    if (host.contains('threads.net') || host.contains('threads.com')) {
      return CustomSource(
        id: 'src_${DateTime.now().millisecondsSinceEpoch}',
        name: customName?.isNotEmpty == true ? customName! : 'Threads',
        platformKey: 'threads',
        baseUrl: 'https://www.threads.net',
        feedEndpoint: path,
        type: SourceType.webPlatform,
      );
    }

    return CustomSource(
      id: 'src_${DateTime.now().millisecondsSinceEpoch}',
      name: customName?.isNotEmpty == true ? customName! : uri.host,
      platformKey: 'custom',
      baseUrl: base,
      feedEndpoint: '$path${uri.hasQuery ? '?${uri.query}' : ''}',
      type: SourceType.htmlAuto,
    );
  }

  Future<void> refreshFeed() async {
    setState(() {
      loading = true;
      statusMessage = 'Construyendo Para Ti...';
    });

    final conn = await Connectivity().checkConnectivity();
    final online = !conn.contains(ConnectivityResult.none);
    final onWifi = conn.contains(ConnectivityResult.wifi);

    if (!online) {
      setState(() {
        loading = false;
        statusMessage = 'Sin conexión: modo local';
      });
      return;
    }

    List<FeedItem> gathered = [];

    for (final src in sources.where((s) => s.enabled)) {
      try {
        if (src.type == SourceType.redditJson) {
          final url = Uri.parse('${src.baseUrl}${src.feedEndpoint}');
          final res = await http.get(url, headers: {'User-Agent': 'AbyssalApp/2.1'}).timeout(const Duration(seconds: 12));
          if (res.statusCode == 200) {
            final data = jsonDecode(res.body);
            final children = (data['data']?['children'] as List?) ?? [];
            for (final c in children.take(20)) {
              final d = c['data'];
              if (d == null) continue;
              final title = d['title']?.toString() ?? 'Post de Reddit';
              final permalink = 'https://www.reddit.com${d['permalink'] ?? ''}';
              var thumb = d['url_overridden_by_dest']?.toString() ?? '';
              if (!thumb.endsWith('.jpg') && !thumb.endsWith('.png') && !thumb.endsWith('.webp')) {
                final t = d['thumbnail']?.toString() ?? '';
                thumb = t.startsWith('http') ? t : '';
              }
              final id = '${src.id}_${permalink.hashCode}';
              final prev = feedItems.where((x) => x.id == id).firstOrNull;
              gathered.add(FeedItem(
                id: id,
                sourceName: src.name,
                platformKey: 'reddit',
                title: title,
                thumbnailUrl: thumb,
                contentUrl: permalink,
                localPath: prev?.localPath,
                inVault: prev?.inVault ?? false,
                isLiked: prev?.isLiked ?? false,
                isShared: prev?.isShared ?? false,
                comments: prev?.comments,
              ));
            }
          }
        } else if (src.type == SourceType.youtubeRss) {
          final url = Uri.parse('${src.baseUrl}${src.feedEndpoint}');
          final res = await http.get(url).timeout(const Duration(seconds: 12));
          if (res.statusCode == 200) {
            final doc = xml.XmlDocument.parse(res.body);
            final entries = doc.findAllElements('entry');
            for (final entry in entries.take(20)) {
              final title = entry.findElements('title').firstOrNull?.innerText ?? 'Video de YouTube';
              final link = entry.findElements('link').firstOrNull?.getAttribute('href') ?? '';
              final thumb = entry.findElements('media:thumbnail').firstOrNull?.getAttribute('url') ?? '';
              if (link.isNotEmpty) {
                final id = '${src.id}_${link.hashCode}';
                final prev = feedItems.where((x) => x.id == id).firstOrNull;
                gathered.add(FeedItem(
                  id: id,
                  sourceName: src.name,
                  platformKey: 'youtube',
                  title: title,
                  thumbnailUrl: thumb,
                  contentUrl: link,
                  localPath: prev?.localPath,
                  inVault: prev?.inVault ?? false,
                  isLiked: prev?.isLiked ?? false,
                  isShared: prev?.isShared ?? false,
                  comments: prev?.comments,
                ));
              }
            }
          }
        } else if (src.type == SourceType.webPlatform) {
          // Tarjeta directa integrada en el "Para ti" sin categorías ni pasos intermedios
          final fullUrl = '${src.baseUrl}${src.feedEndpoint}';
          final id = '${src.id}_direct_feed';
          final prev = feedItems.where((x) => x.id == id).firstOrNull;
          gathered.add(FeedItem(
            id: id,
            sourceName: src.name,
            platformKey: src.platformKey,
            title: '${src.name} — Feed continuo',
            thumbnailUrl: '',
            contentUrl: fullUrl,
            isDirectStreamCard: true,
            localPath: prev?.localPath,
            inVault: prev?.inVault ?? false,
            isLiked: prev?.isLiked ?? false,
            isShared: prev?.isShared ?? false,
            comments: prev?.comments,
          ));
        } else {
          final url = Uri.parse('${src.baseUrl}${src.feedEndpoint}');
          final res = await http.get(url, headers: {
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/126.0 Safari/537.36'
          }).timeout(const Duration(seconds: 12));
          if (res.statusCode == 200) {
            final doc = html_parser.parse(res.body);
            final nodes = doc.querySelectorAll(src.itemSelector);
            for (final n in nodes.take(25)) {
              final linkEl = n.querySelector(src.linkSelector);
              final rawLink = linkEl?.attributes['href'] ?? '';
              if (rawLink.isEmpty || rawLink.startsWith('#') || rawLink.startsWith('javascript:')) continue;

              final titleEl = n.querySelector(src.titleSelector);
              final title = (titleEl?.text.trim().isNotEmpty == true
                      ? titleEl!.text.trim()
                      : (linkEl?.attributes['title'] ?? ''))
                  .trim();
              if (title.isEmpty) continue;

              final imgEl = n.querySelector(src.thumbSelector);
              final rawThumb = imgEl?.attributes['data-src'] ??
                  imgEl?.attributes['data-lazy-src'] ??
                  imgEl?.attributes['data-original'] ??
                  imgEl?.attributes['src'] ??
                  '';

              final fullThumb = rawThumb.startsWith('http')
                  ? rawThumb
                  : (rawThumb.startsWith('//')
                      ? 'https:$rawThumb'
                      : (rawThumb.isEmpty ? '' : '${src.baseUrl}${rawThumb.startsWith('/') ? '' : '/'}$rawThumb'));
              final fullLink = rawLink.startsWith('http')
                  ? rawLink
                  : (rawLink.startsWith('//')
                      ? 'https:$rawLink'
                      : '${src.baseUrl}${rawLink.startsWith('/') ? '' : '/'}$rawLink');

              final id = '${src.id}_${fullLink.hashCode}';
              final prev = feedItems.where((x) => x.id == id).firstOrNull;
              gathered.add(FeedItem(
                id: id,
                sourceName: src.name,
                platformKey: src.platformKey,
                title: title,
                thumbnailUrl: fullThumb,
                contentUrl: fullLink,
                localPath: prev?.localPath,
                inVault: prev?.inVault ?? false,
                isLiked: prev?.isLiked ?? false,
                isShared: prev?.isShared ?? false,
                comments: prev?.comments,
              ));
            }
          }
        }
      } catch (_) {}
    }

    final preserved = feedItems
        .where((x) => (x.inVault || x.isLiked || x.comments.isNotEmpty) && !gathered.any((g) => g.id == x.id))
        .toList();

    gathered.shuffle();

    setState(() {
      feedItems = [...preserved, ...gathered];
      loading = false;
      statusMessage = onWifi ? 'Para Ti • Wi-Fi' : 'Para Ti • Conectado';
    });

    await _savePreferences();

    if (autoCacheOnWifi && onWifi) {
      _runWifiFeedCache();
    }
  }

  Future<void> _runWifiFeedCache() async {
    final dir = await getTemporaryDirectory();
    final cacheDir = Directory('${dir.path}/feed_cache');
    if (!await cacheDir.exists()) await cacheDir.create(recursive: true);

    int count = 0;
    for (final item in feedItems) {
      if (count >= maxWifiPreload) break;
      if (item.localPath != null || item.thumbnailUrl.isEmpty) continue;
      try {
        final r = await http.get(Uri.parse(item.thumbnailUrl)).timeout(const Duration(seconds: 10));
        if (r.statusCode == 200) {
          final file = File('${cacheDir.path}/${item.id}.bin');
          await file.writeAsBytes(r.bodyBytes);
          item.localPath = file.path;
          count++;
        }
      } catch (_) {}
    }
    await _savePreferences();
    if (mounted) setState(() {});
  }

  Future<void> _toggleVault(FeedItem item) async {
    if (item.inVault) {
      setState(() => item.inVault = false);
      await _savePreferences();
      return;
    }

    final appDir = await getApplicationDocumentsDirectory();
    final vaultDir = Directory('${appDir.path}/vault');
    if (!await vaultDir.exists()) await vaultDir.create(recursive: true);

    try {
      if (item.thumbnailUrl.isNotEmpty) {
        final r = await http.get(Uri.parse(item.thumbnailUrl)).timeout(const Duration(seconds: 15));
        if (r.statusCode == 200) {
          final f = File('${vaultDir.path}/${item.id}.bin');
          await f.writeAsBytes(r.bodyBytes);
          item.localPath = f.path;
        }
      }
      setState(() => item.inVault = true);
      await _savePreferences();
    } catch (_) {
      setState(() => item.inVault = true);
      await _savePreferences();
    }
  }

  Future<void> _exportJson(BuildContext ctx) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/abyssal_backup_${DateTime.now().millisecondsSinceEpoch}.json');
    final payload = {
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': {
        'gridColumns': gridColumns,
        'blurThumbnails': blurThumbnails,
        'autoCacheOnWifi': autoCacheOnWifi,
        'maxWifiPreload': maxWifiPreload,
      },
      'sources': sources.map((s) => s.toJson()).toList(),
      'savedItems': feedItems
          .where((i) => i.inVault || i.isLiked || i.comments.isNotEmpty)
          .map((i) => i.toJson())
          .toList(),
    };
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    if (ctx.mounted) {
      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('Exportado en: ${file.path}')));
    }
  }

  Future<void> _importJson(BuildContext ctx) async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (picked == null || picked.files.single.path == null) return;
    final raw = await File(picked.files.single.path!).readAsString();
    final data = jsonDecode(raw) as Map<String, dynamic>;

    setState(() {
      if (data['sources'] != null) {
        sources = (data['sources'] as List).map((e) => CustomSource.fromJson(e)).toList();
      }
      if (data['savedItems'] != null) {
        final imported = (data['savedItems'] as List).map((e) => FeedItem.fromJson(e)).toList();
        for (final item in imported) {
          if (!feedItems.any((existing) => existing.id == item.id)) {
            feedItems.insert(0, item);
          }
        }
      }
      final settings = data['settings'] as Map<String, dynamic>?;
      if (settings != null) {
        gridColumns = settings['gridColumns'] ?? gridColumns;
        blurThumbnails = settings['blurThumbnails'] ?? blurThumbnails;
        autoCacheOnWifi = settings['autoCacheOnWifi'] ?? autoCacheOnWifi;
        maxWifiPreload = settings['maxWifiPreload'] ?? maxWifiPreload;
      }
    });
    await _savePreferences();
    if (ctx.mounted) {
      ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Respaldo restaurado')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Abyssal',
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurpleAccent, brightness: Brightness.dark),
      ),
      home: AbyssalHome(
        gridColumns: gridColumns,
        blurThumbnails: blurThumbnails,
        autoCacheOnWifi: autoCacheOnWifi,
        maxWifiPreload: maxWifiPreload,
        sources: sources,
        feedItems: feedItems,
        loading: loading,
        statusMessage: statusMessage,
        onRefresh: refreshFeed,
        onToggleVault: _toggleVault,
        onItemUpdated: () => _savePreferences(),
        onSourcesChanged: (newList) async {
          setState(() => sources = newList);
          await _savePreferences();
        },
        onSettingsChanged: (cols, blur, wifiCache, maxPreload) async {
          setState(() {
            gridColumns = cols;
            blurThumbnails = blur;
            autoCacheOnWifi = wifiCache;
            maxWifiPreload = maxPreload;
          });
          await _savePreferences();
        },
        onExport: _exportJson,
        onImport: _importJson,
      ),
    );
  }
}

class AbyssalHome extends StatefulWidget {
  final int gridColumns;
  final bool blurThumbnails;
  final bool autoCacheOnWifi;
  final int maxWifiPreload;
  final List<CustomSource> sources;
  final List<FeedItem> feedItems;
  final bool loading;
  final String statusMessage;
  final VoidCallback onRefresh;
  final Function(FeedItem) onToggleVault;
  final VoidCallback onItemUpdated;
  final Function(List<CustomSource>) onSourcesChanged;
  final Function(int, bool, bool, int) onSettingsChanged;
  final Function(BuildContext) onExport;
  final Function(BuildContext) onImport;

  const AbyssalHome({
    super.key,
    required this.gridColumns,
    required this.blurThumbnails,
    required this.autoCacheOnWifi,
    required this.maxWifiPreload,
    required this.sources,
    required this.feedItems,
    required this.loading,
    required this.statusMessage,
    required this.onRefresh,
    required this.onToggleVault,
    required this.onItemUpdated,
    required this.onSourcesChanged,
    required this.onSettingsChanged,
    required this.onExport,
    required this.onImport,
  });

  @override
  State<AbyssalHome> createState() => _AbyssalHomeState();
}

class _AbyssalHomeState extends State<AbyssalHome> {
  int tabIndex = 0;

  void _openInAppWebView(String url, String title, {VoidCallback? onLoginConfirmed}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => InAppPortalScreen(
          initialUrl: url,
          title: title,
          onConfirmLogin: onLoginConfirmed,
        ),
      ),
    );
  }

  void _openCommentsSheet(FeedItem item) {
    final commentCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
          left: 16,
          right: 16,
          top: 16,
        ),
        child: StatefulBuilder(
          builder: (ctx, setModalState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Comentarios y Notas', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openInAppWebView(item.contentUrl, item.sourceName);
                    },
                    icon: const Icon(Icons.open_in_browser, size: 18),
                    label: const Text('Comentar en la red'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (item.comments.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text('Sin comentarios guardados aún.', style: TextStyle(color: Colors.grey)),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: item.comments.length,
                    itemBuilder: (_, i) => ListTile(
                      dense: true,
                      leading: const Icon(Icons.chat_bubble_outline, size: 16),
                      title: Text(item.comments[i]),
                    ),
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: commentCtrl,
                      decoration: const InputDecoration(hintText: 'Escribe un comentario...'),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.send),
                    onPressed: () {
                      if (commentCtrl.text.trim().isNotEmpty) {
                        setModalState(() => item.comments.add(commentCtrl.text.trim()));
                        setState(() {});
                        widget.onItemUpdated();
                        commentCtrl.clear();
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openAddSourceModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DefaultTabController(
        length: 2,
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SizedBox(
            height: 480,
            child: Column(
              children: [
                const TabBar(
                  tabs: [
                    Tab(icon: Icon(Icons.apps), text: 'Preconfigurado'),
                    Tab(icon: Icon(Icons.auto_fix_high), text: 'Personalizado'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          _presetTile(
                            ctx,
                            name: 'TikTok Para Ti',
                            subtitle: 'Inicia sesión y agrégala directo al Para Ti',
                            platformKey: 'tiktok',
                            loginUrl: 'https://www.tiktok.com/login',
                            feedUrl: 'https://www.tiktok.com/foryou',
                            type: SourceType.webPlatform,
                          ),
                          _presetTile(
                            ctx,
                            name: 'YouTube',
                            subtitle: 'Inicia sesión y súmala directo al Para Ti',
                            platformKey: 'youtube',
                            loginUrl: 'https://accounts.google.com/ServiceLogin?service=youtube',
                            feedUrl: 'https://www.youtube.com',
                            type: SourceType.webPlatform,
                          ),
                          _presetTile(
                            ctx,
                            name: 'Instagram',
                            subtitle: 'Inicia sesión y súmala directo al Para Ti',
                            platformKey: 'instagram',
                            loginUrl: 'https://www.instagram.com/accounts/login/',
                            feedUrl: 'https://www.instagram.com/',
                            type: SourceType.webPlatform,
                          ),
                          _presetTile(
                            ctx,
                            name: 'Threads',
                            subtitle: 'Inicia sesión y súmala directo al Para Ti',
                            platformKey: 'threads',
                            loginUrl: 'https://www.threads.net/login',
                            feedUrl: 'https://www.threads.net/',
                            type: SourceType.webPlatform,
                          ),
                          _presetTile(
                            ctx,
                            name: 'Reddit',
                            subtitle: 'Feed nativo + inicio de sesión en tu cuenta',
                            platformKey: 'reddit',
                            loginUrl: 'https://www.reddit.com/login/',
                            feedUrl: 'https://www.reddit.com/r/popular.json',
                            type: SourceType.redditJson,
                          ),
                        ],
                      ),
                      _CustomAutoDetectForm(
                        onAdd: (newSource) {
                          widget.onSourcesChanged([...widget.sources, newSource]);
                          Navigator.pop(ctx);
                          widget.onRefresh();
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _presetTile(
    BuildContext ctx, {
    required String name,
    required String subtitle,
    required String platformKey,
    required String loginUrl,
    required String feedUrl,
    required SourceType type,
  }) {
    final uri = Uri.parse(feedUrl);
    return Card(
      child: ListTile(
        leading: const Icon(Icons.public),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        trailing: FilledButton(
          onPressed: () {
            final src = CustomSource(
              id: 'preset_${platformKey}_${DateTime.now().millisecondsSinceEpoch}',
              name: name,
              platformKey: platformKey,
              baseUrl: '${uri.scheme}://${uri.host}',
              feedEndpoint: uri.path.isEmpty ? '/' : uri.path,
              type: type,
              isLoggedIn: true,
            );
            widget.onSourcesChanged([...widget.sources, src]);
            Navigator.pop(ctx);
            _openInAppWebView(
              loginUrl,
              'Iniciar sesión en $name',
              onLoginConfirmed: () => widget.onRefresh(),
            );
          },
          child: const Text('Iniciar sesión'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vaultList = widget.feedItems.where((i) => i.inVault).toList();
    final likedList = widget.feedItems.where((i) => i.isLiked).toList();
    final commentedList = widget.feedItems.where((i) => i.comments.isNotEmpty).toList();

    final pages = [
      // 0: FEED "PARA TI" (Todo mezclado directo, sin entrar a categorías)
      RefreshIndicator(
        onRefresh: () async => widget.onRefresh(),
        child: widget.feedItems.isEmpty
            ? ListView(
                children: const [
                  SizedBox(height: 120),
                  Center(child: Text('Tu Para Ti está vacío. Añade fuentes en Ajustes.')),
                ],
              )
            : GridView.builder(
                padding: const EdgeInsets.all(8),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: widget.gridColumns,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                  childAspectRatio: widget.gridColumns == 1 ? 1.18 : 0.72,
                ),
                itemCount: widget.feedItems.length,
                itemBuilder: (_, i) {
                  final item = widget.feedItems[i];
                  return Card(
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _openInAppWebView(item.contentUrl, item.sourceName),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: ColorFiltered(
                              colorFilter: widget.blurThumbnails
                                  ? const ColorFilter.mode(Colors.black54, BlendMode.darken)
                                  : const ColorFilter.mode(Colors.transparent, BlendMode.dst),
                              child: item.localPath != null && File(item.localPath!).existsSync()
                                  ? Image.file(File(item.localPath!), fit: BoxFit.cover)
                                  : (item.thumbnailUrl.isNotEmpty
                                      ? Image.network(
                                          item.thumbnailUrl,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.play_circle_outline, size: 42)),
                                        )
                                      : Container(
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              colors: [
                                                Colors.deepPurple.withOpacity(0.35),
                                                Colors.indigo.withOpacity(0.15),
                                              ],
                                            ),
                                          ),
                                          child: Center(
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              children: [
                                                const Icon(Icons.play_arrow_rounded, size: 44),
                                                Text(item.sourceName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                                const Text('Toca para ver en Para Ti', style: TextStyle(fontSize: 11, color: Colors.white70)),
                                              ],
                                            ),
                                          ),
                                        )),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
                            child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Text(item.sourceName, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              IconButton(
                                icon: Icon(
                                  item.isLiked ? Icons.favorite : Icons.favorite_border,
                                  color: item.isLiked ? Colors.pinkAccent : null,
                                  size: 20,
                                ),
                                onPressed: () {
                                  setState(() => item.isLiked = !item.isLiked);
                                  widget.onItemUpdated();
                                },
                              ),
                              IconButton(
                                icon: Badge(
                                  isLabelVisible: item.comments.isNotEmpty,
                                  label: Text('${item.comments.length}'),
                                  child: const Icon(Icons.chat_bubble_outline, size: 19),
                                ),
                                onPressed: () => _openCommentsSheet(item),
                              ),
                              IconButton(
                                icon: Icon(
                                  item.isShared ? Icons.repeat_on : Icons.repeat,
                                  color: item.isShared ? Colors.tealAccent : null,
                                  size: 20,
                                ),
                                onPressed: () {
                                  setState(() => item.isShared = !item.isShared);
                                  widget.onItemUpdated();
                                },
                              ),
                              IconButton(
                                icon: Icon(
                                  item.inVault ? Icons.bookmark : Icons.bookmark_border,
                                  color: item.inVault ? Colors.amberAccent : null,
                                  size: 20,
                                ),
                                onPressed: () => widget.onToggleVault(item),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),

      // 1: BÓVEDA OFFLINE
      vaultList.isEmpty
          ? const Center(child: Text('Tu Bóveda offline está vacía.'))
          : ListView.builder(
              itemCount: vaultList.length,
              itemBuilder: (_, i) {
                final v = vaultList[i];
                return ListTile(
                  leading: const Icon(Icons.lock),
                  title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(v.sourceName),
                  onTap: () => _openInAppWebView(v.contentUrl, v.sourceName),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => widget.onToggleVault(v),
                  ),
                );
              },
            ),

      // 2: PERFIL UNIFICADO
      DefaultTabController(
        length: 3,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              color: Colors.white.withOpacity(0.03),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _profileChip('TikTok', 'https://www.tiktok.com/profile'),
                    _profileChip('YouTube', 'https://www.youtube.com/feed/you'),
                    _profileChip('Instagram', 'https://www.instagram.com/'),
                    _profileChip('Threads', 'https://www.threads.net/'),
                    _profileChip('Reddit', 'https://www.reddit.com/user/me/'),
                  ],
                ),
              ),
            ),
            TabBar(
              tabs: [
                Tab(text: 'Likes (${likedList.length})'),
                Tab(text: 'Compartidos (${widget.feedItems.where((e) => e.isShared).length})'),
                Tab(text: 'Comentados (${commentedList.length})'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildSimpleItemList(likedList, 'Aún no tienes Likes guardados.'),
                  _buildSimpleItemList(widget.feedItems.where((e) => e.isShared).toList(), 'Aún no tienes Compartidos.'),
                  _buildSimpleItemList(commentedList, 'Aún no tienes Comentarios.'),
                ],
              ),
            ),
          ],
        ),
      ),

      // 3: AJUSTES Y FUENTES
      ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Fuentes en tu Para Ti', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              FilledButton.icon(
                onPressed: _openAddSourceModal,
                icon: const Icon(Icons.add),
                label: const Text('Añadir'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...widget.sources.map((s) => Card(
                child: ListTile(
                  title: Text(s.name),
                  subtitle: Text('${s.baseUrl}${s.feedEndpoint}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(
                        value: s.enabled,
                        onChanged: (val) {
                          s.enabled = val;
                          widget.onSourcesChanged([...widget.sources]);
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                        onPressed: () {
                          final updated = widget.sources.where((item) => item.id != s.id).toList();
                          widget.onSourcesChanged(updated);
                        },
                      ),
                    ],
                  ),
                ),
              )),
          const Divider(height: 28),
          const Text('Sistema Offline & Apariencia', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          SwitchListTile(
            title: const Text('Caché de Feed automática en Wi-Fi'),
            value: widget.autoCacheOnWifi,
            onChanged: (v) => widget.onSettingsChanged(widget.gridColumns, widget.blurThumbnails, v, widget.maxWifiPreload),
          ),
          ListTile(
            title: Text('Precarga máxima en Wi-Fi: ${widget.maxWifiPreload}'),
            subtitle: Slider(
              min: 5,
              max: 50,
              divisions: 9,
              value: widget.maxWifiPreload.toDouble(),
              onChanged: (v) => widget.onSettingsChanged(widget.gridColumns, widget.blurThumbnails, widget.autoCacheOnWifi, v.toInt()),
            ),
          ),
          SwitchListTile(
            title: const Text('Modo discreto en miniaturas'),
            value: widget.blurThumbnails,
            onChanged: (v) => widget.onSettingsChanged(widget.gridColumns, v, widget.autoCacheOnWifi, widget.maxWifiPreload),
          ),
          ListTile(
            title: Text('Columnas del Feed: ${widget.gridColumns}'),
            subtitle: Slider(
              min: 1,
              max: 3,
              divisions: 2,
              value: widget.gridColumns.toDouble(),
              onChanged: (v) => widget.onSettingsChanged(v.toInt(), widget.blurThumbnails, widget.autoCacheOnWifi, widget.maxWifiPreload),
            ),
          ),
          const Divider(height: 28),
          const Text('Respaldo (.JSON)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => widget.onExport(context),
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Exportar .JSON'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => widget.onImport(context),
                  icon: const Icon(Icons.file_open),
                  label: const Text('Importar .JSON'),
                ),
              ),
            ],
          ),
        ],
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Abyssal'),
            Text(widget.statusMessage, style: const TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
        actions: [
          if (widget.loading)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            IconButton(icon: const Icon(Icons.refresh), onPressed: widget.onRefresh),
        ],
      ),
      body: pages[tabIndex],
      bottomNavigationBar: NavigationBar(
        selectedIndex: tabIndex,
        onDestinationSelected: (i) => setState(() => tabIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.whatshot), label: 'Para Ti'),
          NavigationDestination(icon: Icon(Icons.inventory_2), label: 'Bóveda'),
          NavigationDestination(icon: Icon(Icons.person), label: 'Perfil'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'Ajustes'),
        ],
      ),
    );
  }

  Widget _profileChip(String label, String url) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ActionChip(
        avatar: const Icon(Icons.account_circle, size: 18),
        label: Text(label),
        onPressed: () => _openInAppWebView(url, 'Mi perfil en $label'),
      ),
    );
  }

  Widget _buildSimpleItemList(List<FeedItem> list, String emptyMsg) {
    if (list.isEmpty) return Center(child: Text(emptyMsg));
    return ListView.builder(
      itemCount: list.length,
      itemBuilder: (_, i) {
        final item = list[i];
        return ListTile(
          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(item.sourceName),
          onTap: () => _openInAppWebView(item.contentUrl, item.sourceName),
        );
      },
    );
  }
}

class _CustomAutoDetectForm extends StatefulWidget {
  final Function(CustomSource) onAdd;
  const _CustomAutoDetectForm({required this.onAdd});

  @override
  State<_CustomAutoDetectForm> createState() => _CustomAutoDetectFormState();
}

class _CustomAutoDetectFormState extends State<_CustomAutoDetectForm> {
  final urlCtrl = TextEditingController();
  final nameCtrl = TextEditingController();
  CustomSource? detectedPreview;

  void _analyzeLink(String value) {
    if (value.trim().length < 4) {
      setState(() => detectedPreview = null);
      return;
    }
    try {
      final src = _AbyssalAppState.smartDetectSource(value, customName: nameCtrl.text.trim());
      setState(() => detectedPreview = src);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Pega cualquier enlace y se integrará directo en tu Para Ti:', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        TextField(
          controller: urlCtrl,
          onChanged: _analyzeLink,
          decoration: const InputDecoration(
            labelText: 'Enlace (TikTok, YouTube, Reddit, IG, Threads o Web)',
            hintText: 'https://...',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: nameCtrl,
          onChanged: (_) => _analyzeLink(urlCtrl.text),
          decoration: const InputDecoration(
            labelText: 'Nombre personalizado (opcional)',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        if (detectedPreview != null)
          Card(
            color: Colors.deepPurple.withOpacity(0.15),
            child: ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.greenAccent),
              title: Text('Detectado: ${detectedPreview!.name}'),
              subtitle: Text('Modo: ${detectedPreview!.type.name} • Ruta: ${detectedPreview!.feedEndpoint}'),
            ),
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: detectedPreview == null ? null : () => widget.onAdd(detectedPreview!),
          icon: const Icon(Icons.bolt),
          label: const Text('Conectar al Para Ti'),
        ),
      ],
    );
  }
}

class InAppPortalScreen extends StatefulWidget {
  final String initialUrl;
  final String title;
  final VoidCallback? onConfirmLogin;

  const InAppPortalScreen({
    super.key,
    required this.initialUrl,
    required this.title,
    this.onConfirmLogin,
  });

  @override
  State<InAppPortalScreen> createState() => _InAppPortalScreenState();
}

class _InAppPortalScreenState extends State<InAppPortalScreen> {
  late final WebViewController controller;
  bool loadingPage = true;
  String? errorMessage;

  @override
  void initState() {
    super.initState();
    final params = const PlatformWebViewControllerCreationParams();
    final webCtrl = WebViewController.fromPlatformCreationParams(params);

    if (webCtrl.platform is AndroidWebViewController) {
      final androidCtrl = webCtrl.platform as AndroidWebViewController;
      androidCtrl.setMediaPlaybackRequiresUserGesture(false);
      AndroidWebViewCookieManager().setAcceptThirdPartyCookies(androidCtrl, true);
    }

    webCtrl
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36')
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) {
              setState(() {
                loadingPage = true;
                errorMessage = null;
              });
            }
          },
          onPageFinished: (_) {
            if (mounted) setState(() => loadingPage = false);
          },
          onWebResourceError: (err) {
            // Ignora errores menores de subrecursos si la página principal ya cargó
            if (err.isForMainFrame == true && mounted) {
              setState(() {
                loadingPage = false;
                errorMessage = '${err.description} (${err.errorCode})';
              });
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.initialUrl));

    controller = webCtrl;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, style: const TextStyle(fontSize: 15)),
        actions: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () async {
              if (await controller.canGoBack()) controller.goBack();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(() => errorMessage = null);
              controller.reload();
            },
          ),
          if (widget.onConfirmLogin != null)
            TextButton(
              onPressed: () {
                widget.onConfirmLogin!();
                Navigator.pop(context);
              },
              child: const Text('Listo'),
            ),
        ],
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: controller),
          if (loadingPage) const LinearProgressIndicator(),
          if (errorMessage != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.warning_amber_rounded, size: 42, color: Colors.amberAccent),
                    const SizedBox(height: 8),
                    Text(errorMessage!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () {
                        setState(() => errorMessage = null);
                        controller.reload();
                      },
                      icon: const Icon(Icons.refresh),
                      label: const Text('Reintentar'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
