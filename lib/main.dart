// Esta version fue optimizada en exclusiva por: Gemini AI
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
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
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AbyssalRootApp());
}

// ============================================================================
// CAPA 1: MODELOS DE DATOS (lib/models/abyssal_models.dart)
// ============================================================================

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

class AbyssalSettings {
  String operatorName;
  bool setupCompleted;
  int gridColumns;
  bool blurThumbnails;
  bool autoCacheOnWifi;
  int maxWifiPreload;
  int accentSeedIndex;

  AbyssalSettings({
    this.operatorName = 'Explorador',
    this.setupCompleted = false,
    this.gridColumns = 1,
    this.blurThumbnails = false,
    this.autoCacheOnWifi = true,
    this.maxWifiPreload = 15,
    this.accentSeedIndex = 0,
  });

  Map<String, dynamic> toJson() => {
        'operatorName': operatorName,
        'setupCompleted': setupCompleted,
        'gridColumns': gridColumns,
        'blurThumbnails': blurThumbnails,
        'autoCacheOnWifi': autoCacheOnWifi,
        'maxWifiPreload': maxWifiPreload,
        'accentSeedIndex': accentSeedIndex,
      };

  factory AbyssalSettings.fromJson(Map<String, dynamic> j) => AbyssalSettings(
        operatorName: j['operatorName'] ?? 'Explorador',
        setupCompleted: j['setupCompleted'] ?? false,
        gridColumns: j['gridColumns'] ?? 1,
        blurThumbnails: j['blurThumbnails'] ?? false,
        autoCacheOnWifi: j['autoCacheOnWifi'] ?? true,
        maxWifiPreload: j['maxWifiPreload'] ?? 15,
        accentSeedIndex: j['accentSeedIndex'] ?? 0,
      );
}

// ============================================================================
// CAPA 2: MOTOR DE LÓGICA Y DATOS (lib/services/abyssal_engine.dart)
// ============================================================================

class AbyssalEngine extends ChangeNotifier {
  AbyssalSettings settings = AbyssalSettings();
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
  bool isLoading = false;
  String statusMessage = 'Iniciando núcleo...';

  static const List<Color> accentPalette = [
    Color(0xFF8B5CF6), // Nebulosa Violeta
    Color(0xFF06B6D4), // Horizonte Cian
    Color(0xFFF59E0B), // Corona Solar
    Color(0xFFEC4899), // Supernova Rosa
  ];

  Color get currentAccent => accentPalette[settings.accentSeedIndex % accentPalette.length];

  Future<void> initEngine() async {
    final prefs = await SharedPreferences.getInstance();
    final rawSettings = prefs.getString('abyssal_settings');
    if (rawSettings != null) {
      settings = AbyssalSettings.fromJson(jsonDecode(rawSettings));
    }
    final rawSources = prefs.getString('abyssal_sources');
    if (rawSources != null) {
      final list = jsonDecode(rawSources) as List;
      sources = list.map((e) => CustomSource.fromJson(e)).toList();
    }
    final rawItems = prefs.getString('abyssal_feed_items');
    if (rawItems != null) {
      final list = jsonDecode(rawItems) as List;
      feedItems = list.map((e) => FeedItem.fromJson(e)).toList();
    }
    notifyListeners();
    if (settings.setupCompleted) {
      await refreshFeed();
    }
  }

  Future<void> persistAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('abyssal_settings', jsonEncode(settings.toJson()));
    await prefs.setString('abyssal_sources', jsonEncode(sources.map((s) => s.toJson()).toList()));
    await prefs.setString('abyssal_feed_items', jsonEncode(feedItems.map((i) => i.toJson()).toList()));
    notifyListeners();
  }

  Future<void> completeSetup({
    required String operatorName,
    required bool autoCacheWifi,
    required int accentIndex,
    required List<CustomSource> selectedSources,
  }) async {
    settings.operatorName = operatorName.trim().isEmpty ? 'Explorador' : operatorName.trim();
    settings.autoCacheOnWifi = autoCacheWifi;
    settings.accentSeedIndex = accentIndex;
    settings.setupCompleted = true;
    sources = selectedSources;
    await persistAll();
    await refreshFeed();
  }

  Future<void> reopenSetupWizard() async {
    settings.setupCompleted = false;
    await persistAll();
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
    isLoading = true;
    statusMessage = 'Sincronizando Para Ti...';
    notifyListeners();

    final conn = await Connectivity().checkConnectivity();
    final online = !conn.contains(ConnectivityResult.none);
    final onWifi = conn.contains(ConnectivityResult.wifi);

    if (!online) {
      isLoading = false;
      statusMessage = 'Sin conexión • Modo Offline activo';
      notifyListeners();
      return;
    }

    List<FeedItem> gathered = [];

    for (final src in sources.where((s) => s.enabled)) {
      try {
        if (src.type == SourceType.redditJson) {
          final url = Uri.parse('${src.baseUrl}${src.feedEndpoint}');
          final res = await http.get(url, headers: {'User-Agent': 'AbyssalApp/2.2'}).timeout(const Duration(seconds: 12));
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
          final fullUrl = '${src.baseUrl}${src.feedEndpoint}';
          final id = '${src.id}_direct_feed';
          final prev = feedItems.where((x) => x.id == id).firstOrNull;
          gathered.add(FeedItem(
            id: id,
            sourceName: src.name,
            platformKey: src.platformKey,
            title: '${src.name} — Flujo directo',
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
    feedItems = [...preserved, ...gathered];
    isLoading = false;
    statusMessage = onWifi ? 'Para Ti • Wi-Fi listo' : 'Para Ti • En línea';
    await persistAll();

    if (settings.autoCacheOnWifi && onWifi) {
      unawaited(_runWifiFeedCache());
    }
  }

  Future<void> _runWifiFeedCache() async {
    final dir = await getTemporaryDirectory();
    final cacheDir = Directory('${dir.path}/feed_cache');
    if (!await cacheDir.exists()) await cacheDir.create(recursive: true);

    int count = 0;
    for (final item in feedItems) {
      if (count >= settings.maxWifiPreload) break;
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
    await persistAll();
  }

  Future<void> toggleVault(FeedItem item) async {
    if (item.inVault) {
      item.inVault = false;
      await persistAll();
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
    } catch (_) {}
    item.inVault = true;
    await persistAll();
  }

  Future<String> exportJson() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/abyssal_backup_${DateTime.now().millisecondsSinceEpoch}.json');
    final payload = {
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': settings.toJson(),
      'sources': sources.map((s) => s.toJson()).toList(),
      'savedItems': feedItems
          .where((i) => i.inVault || i.isLiked || i.comments.isNotEmpty)
          .map((i) => i.toJson())
          .toList(),
    };
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    return file.path;
  }

  Future<bool> importJson() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (picked == null || picked.files.single.path == null) return false;
    final raw = await File(picked.files.single.path!).readAsString();
    final data = jsonDecode(raw) as Map<String, dynamic>;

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
    if (data['settings'] != null) {
      settings = AbyssalSettings.fromJson(data['settings'] as Map<String, dynamic>);
      settings.setupCompleted = true;
    }
    await persistAll();
    return true;
  }
}

// ============================================================================
// CAPA 3: APARIENCIA, ANIMACIONES Y PANTALLAS (lib/screens + lib/widgets)
// ============================================================================

class AbyssalRootApp extends StatefulWidget {
  const AbyssalRootApp({super.key});

  @override
  State<AbyssalRootApp> createState() => _AbyssalRootAppState();
}

class _AbyssalRootAppState extends State<AbyssalRootApp> {
  final AbyssalEngine engine = AbyssalEngine();
  bool booted = false;

  @override
  void initState() {
    super.initState();
    engine.initEngine().then((_) {
      if (mounted) setState(() => booted = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: engine,
      builder: (context, _) {
        final accent = engine.currentAccent;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Abyssal',
          themeMode: ThemeMode.dark,
          darkTheme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
              seedColor: accent,
              brightness: Brightness.dark,
              surface: const Color(0xFF090A0F),
            ),
            scaffoldBackgroundColor: const Color(0xFF090A0F),
          ),
          home: AnimatedSwitcher(
            duration: const Duration(milliseconds: 550),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: !booted
                ? const _BootSplashScreen(key: ValueKey('splash'))
                : (!engine.settings.setupCompleted
                    ? SetupWizardScreen(key: const ValueKey('oobe'), engine: engine)
                    : AbyssalHomeScreen(key: const ValueKey('home'), engine: engine)),
          ),
        );
      },
    );
  }
}

class _BootSplashScreen extends StatefulWidget {
  const _BootSplashScreen({super.key});

  @override
  State<_BootSplashScreen> createState() => _BootSplashScreenState();
}

class _BootSplashScreenState extends State<_BootSplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController ctrl;

  @override
  void initState() {
    super.initState();
    ctrl = AnimationController(vsync: this, duration: const Duration(seconds: 2))..repeat(reverse: true);
  }

  @override
  void dispose() {
    ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: CosmicBackdrop(
        accent: const Color(0xFF8B5CF6),
        child: Center(
          child: ScaleTransition(
            scale: Tween(begin: 0.94, end: 1.04).animate(CurvedAnimation(parent: ctrl, curve: Curves.easeInOut)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white24, width: 1.5),
                    boxShadow: [BoxShadow(color: const Color(0xFF8B5CF6).withOpacity(0.35), blurRadius: 36)],
                  ),
                  child: const Icon(Icons.blur_on, size: 54, color: Colors.white),
                ),
                const SizedBox(height: 18),
                const Text('ABYSSAL', style: TextStyle(fontSize: 24, letterSpacing: 6, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                const Text('Inicializando sistema...', style: TextStyle(color: Colors.white60, fontSize: 13)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Asistente inicial tipo Windows recién instalado (OOBE multi-paso)
class SetupWizardScreen extends StatefulWidget {
  final AbyssalEngine engine;
  const SetupWizardScreen({super.key, required this.engine});

  @override
  State<SetupWizardScreen> createState() => _SetupWizardScreenState();
}

class _SetupWizardScreenState extends State<SetupWizardScreen> {
  final PageController pageCtrl = PageController();
  int step = 0;

  late final TextEditingController nameCtrl;
  int selectedAccent = 0;
  bool wifiCache = true;

  final Map<String, bool> starterPresets = {
    'tiktok': true,
    'youtube': true,
    'reddit': true,
    'instagram': false,
    'threads': false,
  };

  @override
  void initState() {
    super.initState();
    nameCtrl = TextEditingController(text: widget.engine.settings.operatorName);
    selectedAccent = widget.engine.settings.accentSeedIndex;
    wifiCache = widget.engine.settings.autoCacheOnWifi;
  }

  void _nextStep() {
    if (step < 3) {
      pageCtrl.nextPage(duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
    } else {
      _finishSetup();
    }
  }

  void _prevStep() {
    if (step > 0) {
      pageCtrl.previousPage(duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    }
  }

  Future<void> _finishSetup() async {
    final chosen = <CustomSource>[];
    if (starterPresets['tiktok'] == true) {
      chosen.add(CustomSource(
        id: 'preset_tiktok',
        name: 'TikTok Para Ti',
        platformKey: 'tiktok',
        baseUrl: 'https://www.tiktok.com',
        feedEndpoint: '/foryou',
        type: SourceType.webPlatform,
      ));
    }
    if (starterPresets['youtube'] == true) {
      chosen.add(CustomSource(
        id: 'preset_youtube',
        name: 'YouTube',
        platformKey: 'youtube',
        baseUrl: 'https://www.youtube.com',
        feedEndpoint: '/',
        type: SourceType.webPlatform,
      ));
    }
    if (starterPresets['reddit'] == true) {
      chosen.add(CustomSource(
        id: 'preset_reddit',
        name: 'Reddit Popular',
        platformKey: 'reddit',
        baseUrl: 'https://www.reddit.com',
        feedEndpoint: '/r/popular.json',
        type: SourceType.redditJson,
      ));
    }
    if (starterPresets['instagram'] == true) {
      chosen.add(CustomSource(
        id: 'preset_ig',
        name: 'Instagram',
        platformKey: 'instagram',
        baseUrl: 'https://www.instagram.com',
        feedEndpoint: '/',
        type: SourceType.webPlatform,
      ));
    }
    if (starterPresets['threads'] == true) {
      chosen.add(CustomSource(
        id: 'preset_threads',
        name: 'Threads',
        platformKey: 'threads',
        baseUrl: 'https://www.threads.net',
        feedEndpoint: '/',
        type: SourceType.webPlatform,
      ));
    }

    await widget.engine.completeSetup(
      operatorName: nameCtrl.text,
      autoCacheWifi: wifiCache,
      accentIndex: selectedAccent,
      selectedSources: chosen,
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = AbyssalEngine.accentPalette[selectedAccent];
    return Scaffold(
      body: CosmicBackdrop(
        accent: accent,
        child: SafeArea(
          child: Column(
            children: [
              // Indicador superior estilo instalador
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('CONFIGURACIÓN DE ABYSSAL', style: TextStyle(fontSize: 11, letterSpacing: 2, color: Colors.white60)),
                        Text('Paso ${step + 1} de 4', style: const TextStyle(fontSize: 12, color: Colors.white70)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: (step + 1) / 4),
                      duration: const Duration(milliseconds: 350),
                      builder: (_, val, __) => ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(value: val, minHeight: 5, color: accent),
                      ),
                    ),
                  ],
                ),
              ),

              Expanded(
                child: PageView(
                  controller: pageCtrl,
                  physics: const NeverScrollableScrollPhysics(),
                  onPageChanged: (i) => setState(() => step = i),
                  children: [
                    // Pantalla 1: Bienvenida e identidad
                    _wizardPadding(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.auto_awesome, size: 48, color: accent),
                          const SizedBox(height: 16),
                          const Text('¡Te damos la bienvenida a Abyssal!', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, height: 1.15)),
                          const SizedBox(height: 10),
                          const Text('Prepararemos tu feed combinado, bóveda offline y espacios conectados en unos segundos.', style: TextStyle(color: Colors.white70)),
                          const SizedBox(height: 24),
                          TextField(
                            controller: nameCtrl,
                            decoration: const InputDecoration(
                              labelText: '¿Cómo quieres que te llame el sistema?',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Pantalla 2: Estilo visual y acento cósmico
                    _wizardPadding(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.palette_outlined, size: 46, color: accent),
                          const SizedBox(height: 14),
                          const Text('Elige tu energía visual', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          const Text('Podrás cambiar esto cuando quieras desde Ajustes.', style: TextStyle(color: Colors.white70)),
                          const SizedBox(height: 24),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: List.generate(AbyssalEngine.accentPalette.length, (i) {
                              final c = AbyssalEngine.accentPalette[i];
                              final active = selectedAccent == i;
                              return GestureDetector(
                                onTap: () => setState(() => selectedAccent = i),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 220),
                                  width: 64,
                                  height: 64,
                                  decoration: BoxDecoration(
                                    color: c.withOpacity(0.25),
                                    shape: BoxShape.circle,
                                    border: Border.all(color: active ? Colors.white : c, width: active ? 3 : 1.5),
                                  ),
                                  child: active ? const Icon(Icons.check, color: Colors.white) : null,
                                ),
                              );
                            }),
                          ),
                        ],
                      ),
                    ),

                    // Pantalla 3: Redes y fuentes iniciales para el "Para Ti"
                    _wizardPadding(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 12),
                          Icon(Icons.hub_outlined, size: 42, color: accent),
                          const SizedBox(height: 10),
                          const Text('Conecta tu Para Ti inicial', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 6),
                          const Text('Aparecerán mezcladas directamente en tu feed principal.', style: TextStyle(color: Colors.white70)),
                          const SizedBox(height: 14),
                          Expanded(
                            child: ListView(
                              children: starterPresets.keys.map((key) {
                                final label = {
                                  'tiktok': 'TikTok Para Ti',
                                  'youtube': 'YouTube',
                                  'reddit': 'Reddit Popular',
                                  'instagram': 'Instagram',
                                  'threads': 'Threads',
                                }[key]!;
                                return Card(
                                  child: CheckboxListTile(
                                    title: Text(label),
                                    value: starterPresets[key],
                                    activeColor: accent,
                                    onChanged: (v) => setState(() => starterPresets[key] = v ?? false),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Pantalla 4: Privacidad, Offline Wi-Fi y Listo
                    _wizardPadding(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.offline_pin_outlined, size: 48, color: accent),
                          const SizedBox(height: 14),
                          const Text('Modo Offline y últimos ajustes', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 10),
                          const Text('Abyssal separa tu caché automática en Wi-Fi de tu Bóveda manual permanente.', style: TextStyle(color: Colors.white70)),
                          const SizedBox(height: 18),
                          Card(
                            child: SwitchListTile(
                              title: const Text('Precarga automática en Wi-Fi'),
                              subtitle: const Text('Prepara contenido del feed cuando hay Wi-Fi'),
                              value: wifiCache,
                              activeColor: accent,
                              onChanged: (v) => setState(() => wifiCache = v),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Barra inferior de navegación del asistente
              Padding(
                padding: const EdgeInsets.all(20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (step > 0)
                      OutlinedButton(onPressed: _prevStep, child: const Text('Atrás'))
                    else
                      const SizedBox(width: 80),
                    FilledButton.icon(
                      onPressed: _nextStep,
                      icon: Icon(step == 3 ? Icons.check_circle : Icons.arrow_forward),
                      label: Text(step == 3 ? 'Finalizar y entrar' : 'Siguiente'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _wizardPadding({required Widget child}) {
    return Padding(padding: const EdgeInsets.symmetric(horizontal: 22), child: child);
  }
}

class AbyssalHomeScreen extends StatefulWidget {
  final AbyssalEngine engine;
  const AbyssalHomeScreen({super.key, required this.engine});

  @override
  State<AbyssalHomeScreen> createState() => _AbyssalHomeScreenState();
}

class _AbyssalHomeScreenState extends State<AbyssalHomeScreen> {
  int tabIndex = 0;

  void _openPortal(String url, String title, {VoidCallback? onDone}) {
    Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => PortalWebScreen(initialUrl: url, title: title, onConfirm: onDone),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(anim),
            child: child,
          ),
        ),
      ),
    );
  }

  void _openComments(FeedItem item) {
    final ctrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom + 16, left: 16, right: 16, top: 16),
        child: StatefulBuilder(
          builder: (ctx, setSheet) => Column(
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
                      _openPortal(item.contentUrl, item.sourceName);
                    },
                    icon: const Icon(Icons.open_in_browser, size: 18),
                    label: const Text('Abrir en red'),
                  ),
                ],
              ),
              if (item.comments.isEmpty)
                const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: Text('Sin notas aún.', style: TextStyle(color: Colors.white54)))
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 190),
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
                  Expanded(child: TextField(controller: ctrl, decoration: const InputDecoration(hintText: 'Escribe una nota...'))),
                  IconButton(
                    icon: const Icon(Icons.send),
                    onPressed: () {
                      if (ctrl.text.trim().isNotEmpty) {
                        setSheet(() => item.comments.add(ctrl.text.trim()));
                        widget.engine.persistAll();
                        ctrl.clear();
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

  void _openAddModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DefaultTabController(
        length: 2,
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SizedBox(
            height: 490,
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
                          _presetCard(ctx, 'TikTok Para Ti', 'tiktok', 'https://www.tiktok.com/login', 'https://www.tiktok.com/foryou', SourceType.webPlatform),
                          _presetCard(ctx, 'YouTube', 'youtube', 'https://accounts.google.com/ServiceLogin?service=youtube', 'https://www.youtube.com', SourceType.webPlatform),
                          _presetCard(ctx, 'Instagram', 'instagram', 'https://www.instagram.com/accounts/login/', 'https://www.instagram.com/', SourceType.webPlatform),
                          _presetCard(ctx, 'Threads', 'threads', 'https://www.threads.net/login', 'https://www.threads.net/', SourceType.webPlatform),
                          _presetCard(ctx, 'Reddit Popular', 'reddit', 'https://www.reddit.com/login/', 'https://www.reddit.com/r/popular.json', SourceType.redditJson),
                        ],
                      ),
                      _AutoDetectTab(
                        onAdd: (src) async {
                          widget.engine.sources.add(src);
                          await widget.engine.persistAll();
                          if (ctx.mounted) Navigator.pop(ctx);
                          await widget.engine.refreshFeed();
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

  Widget _presetCard(BuildContext ctx, String name, String key, String loginUrl, String feedUrl, SourceType type) {
    final uri = Uri.parse(feedUrl);
    return Card(
      child: ListTile(
        leading: const Icon(Icons.public),
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: const Text('Inicia sesión y agrégala directo al Para Ti', style: TextStyle(fontSize: 12)),
        trailing: FilledButton(
          onPressed: () async {
            final src = CustomSource(
              id: 'preset_${key}_${DateTime.now().millisecondsSinceEpoch}',
              name: name,
              platformKey: key,
              baseUrl: '${uri.scheme}://${uri.host}',
              feedEndpoint: uri.path.isEmpty ? '/' : uri.path,
              type: type,
              isLoggedIn: true,
            );
            widget.engine.sources.add(src);
            await widget.engine.persistAll();
            if (ctx.mounted) Navigator.pop(ctx);
            _openPortal(loginUrl, 'Iniciar sesión • $name', onDone: () => widget.engine.refreshFeed());
          },
          child: const Text('Iniciar sesión'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final eng = widget.engine;
    final accent = eng.currentAccent;
    final vault = eng.feedItems.where((i) => i.inVault).toList();
    final liked = eng.feedItems.where((i) => i.isLiked).toList();
    final shared = eng.feedItems.where((i) => i.isShared).toList();
    final commented = eng.feedItems.where((i) => i.comments.isNotEmpty).toList();

    final pages = [
      // 0: PARA TI (Unificado directo)
      RefreshIndicator(
        onRefresh: eng.refreshFeed,
        child: eng.feedItems.isEmpty
            ? ListView(
                children: const [
                  SizedBox(height: 130),
                  Center(child: Text('Tu Para Ti está vacío. Añade fuentes en Ajustes.')),
                ],
              )
            : GridView.builder(
                padding: const EdgeInsets.all(10),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: eng.settings.gridColumns,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: eng.settings.gridColumns == 1 ? 1.16 : 0.72,
                ),
                itemCount: eng.feedItems.length,
                itemBuilder: (_, i) {
                  final item = eng.feedItems[i];
                  return _FeedCard(
                    item: item,
                    accent: accent,
                    blur: eng.settings.blurThumbnails,
                    onOpen: () => _openPortal(item.contentUrl, item.sourceName),
                    onLike: () {
                      item.isLiked = !item.isLiked;
                      eng.persistAll();
                    },
                    onComment: () => _openComments(item),
                    onShare: () {
                      item.isShared = !item.isShared;
                      eng.persistAll();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(item.isShared ? 'Marcado en Compartidos' : 'Quitado de Compartidos')),
                      );
                    },
                    onVault: () => eng.toggleVault(item),
                  );
                },
              ),
      ),

      // 1: BÓVEDA OFFLINE
      vault.isEmpty
          ? const Center(child: Text('Tu Bóveda offline está vacía.'))
          : ListView.builder(
              itemCount: vault.length,
              itemBuilder: (_, i) {
                final v = vault[i];
                return Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  child: ListTile(
                    leading: Icon(Icons.lock, color: accent),
                    title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(v.sourceName),
                    onTap: () => _openPortal(v.contentUrl, v.sourceName),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => eng.toggleVault(v),
                    ),
                  ),
                );
              },
            ),

      // 2: PERFIL
      DefaultTabController(
        length: 3,
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: Colors.white.withOpacity(0.03)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Hola, ${eng.settings.operatorName}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _chip('TikTok', 'https://www.tiktok.com/profile'),
                        _chip('YouTube', 'https://www.youtube.com/feed/you'),
                        _chip('Instagram', 'https://www.instagram.com/'),
                        _chip('Threads', 'https://www.threads.net/'),
                        _chip('Reddit', 'https://www.reddit.com/user/me/'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            TabBar(
              tabs: [
                Tab(text: 'Likes (${liked.length})'),
                Tab(text: 'Compartidos (${shared.length})'),
                Tab(text: 'Notas (${commented.length})'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _simpleList(liked, 'Sin likes registrados.'),
                  _simpleList(shared, 'Sin compartidos registrados.'),
                  _simpleList(commented, 'Sin notas registradas.'),
                ],
              ),
            ),
          ],
        ),
      ),

      // 3: AJUSTES Y FUENTES
      ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Fuentes en tu Para Ti', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              FilledButton.icon(onPressed: _openAddModal, icon: const Icon(Icons.add), label: const Text('Añadir')),
            ],
          ),
          const SizedBox(height: 8),
          ...eng.sources.map((s) => Card(
                child: ListTile(
                  title: Text(s.name),
                  subtitle: Text('${s.baseUrl}${s.feedEndpoint}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(
                        value: s.enabled,
                        activeColor: accent,
                        onChanged: (v) {
                          s.enabled = v;
                          eng.persistAll();
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                        onPressed: () {
                          eng.sources.removeWhere((item) => item.id == s.id);
                          eng.persistAll();
                        },
                      ),
                    ],
                  ),
                ),
              )),
          const Divider(height: 28),
          const Text('Asistente y Apariencia', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ListTile(
            leading: const Icon(Icons.desktop_windows_outlined),
            title: const Text('Reabrir asistente inicial (estilo Windows)'),
            onTap: eng.reopenSetupWizard,
          ),
          SwitchListTile(
            title: const Text('Caché de Feed automática en Wi-Fi'),
            value: eng.settings.autoCacheOnWifi,
            activeColor: accent,
            onChanged: (v) {
              eng.settings.autoCacheOnWifi = v;
              eng.persistAll();
            },
          ),
          ListTile(
            title: Text('Precarga máxima en Wi-Fi: ${eng.settings.maxWifiPreload}'),
            subtitle: Slider(
              min: 5,
              max: 50,
              divisions: 9,
              value: eng.settings.maxWifiPreload.toDouble(),
              onChanged: (v) {
                eng.settings.maxWifiPreload = v.toInt();
                eng.persistAll();
              },
            ),
          ),
          SwitchListTile(
            title: const Text('Modo discreto en miniaturas'),
            value: eng.settings.blurThumbnails,
            activeColor: accent,
            onChanged: (v) {
              eng.settings.blurThumbnails = v;
              eng.persistAll();
            },
          ),
          ListTile(
            title: Text('Columnas del Feed: ${eng.settings.gridColumns}'),
            subtitle: Slider(
              min: 1,
              max: 3,
              divisions: 2,
              value: eng.settings.gridColumns.toDouble(),
              onChanged: (v) {
                eng.settings.gridColumns = v.toInt();
                eng.persistAll();
              },
            ),
          ),
          const Divider(height: 28),
          const Text('Portabilidad (.JSON)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final path = await eng.exportJson();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Exportado: $path')));
                    }
                  },
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Exportar'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final ok = await eng.importJson();
                    if (ok && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Respaldo importado')));
                    }
                  },
                  icon: const Icon(Icons.file_open),
                  label: const Text('Importar'),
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
            const Text('Abyssal', style: TextStyle(fontWeight: FontWeight.w700)),
            Text(eng.statusMessage, style: const TextStyle(fontSize: 11, color: Colors.white60)),
          ],
        ),
        actions: [
          if (eng.isLoading)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            IconButton(icon: const Icon(Icons.refresh), onPressed: eng.refreshFeed),
        ],
      ),
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 260),
        child: KeyedSubtree(key: ValueKey(tabIndex), child: pages[tabIndex]),
      ),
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

  Widget _chip(String label, String url) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ActionChip(
        avatar: const Icon(Icons.account_circle, size: 18),
        label: Text(label),
        onPressed: () => _openPortal(url, 'Perfil • $label'),
      ),
    );
  }

  Widget _simpleList(List<FeedItem> items, String empty) {
    if (items.isEmpty) return Center(child: Text(empty, style: const TextStyle(color: Colors.white54)));
    return ListView.builder(
      itemCount: items.length,
      itemBuilder: (_, i) => ListTile(
        title: Text(items[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(items[i].sourceName),
        onTap: () => _openPortal(items[i].contentUrl, items[i].sourceName),
      ),
    );
  }
}

class _FeedCard extends StatelessWidget {
  final FeedItem item;
  final Color accent;
  final bool blur;
  final VoidCallback onOpen;
  final VoidCallback onLike;
  final VoidCallback onComment;
  final VoidCallback onShare;
  final VoidCallback onVault;

  const _FeedCard({
    required this.item,
    required this.accent,
    required this.blur,
    required this.onOpen,
    required this.onLike,
    required this.onComment,
    required this.onShare,
    required this.onVault,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ColorFiltered(
                colorFilter: blur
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
                                colors: [accent.withOpacity(0.32), Colors.black26],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                            ),
                            child: Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.play_circle_fill, size: 46, color: accent),
                                  const SizedBox(height: 6),
                                  Text(item.sourceName, style: const TextStyle(fontWeight: FontWeight.bold)),
                                  const Text('Toca para abrir en el Para Ti', style: TextStyle(fontSize: 11, color: Colors.white70)),
                                ],
                              ),
                            ),
                          )),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
              child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(item.sourceName, style: const TextStyle(fontSize: 11, color: Colors.white54)),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                IconButton(
                  icon: Icon(item.isLiked ? Icons.favorite : Icons.favorite_border, color: item.isLiked ? Colors.pinkAccent : null, size: 20),
                  onPressed: onLike,
                ),
                IconButton(
                  icon: Badge(
                    isLabelVisible: item.comments.isNotEmpty,
                    label: Text('${item.comments.length}'),
                    child: const Icon(Icons.chat_bubble_outline, size: 19),
                  ),
                  onPressed: onComment,
                ),
                IconButton(
                  icon: Icon(item.isShared ? Icons.repeat_on : Icons.repeat, color: item.isShared ? Colors.tealAccent : null, size: 20),
                  onPressed: onShare,
                ),
                IconButton(
                  icon: Icon(item.inVault ? Icons.bookmark : Icons.bookmark_border, color: Colors.amberAccent, size: 20),
                  onPressed: onVault,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AutoDetectTab extends StatefulWidget {
  final Function(CustomSource) onAdd;
  const _AutoDetectTab({required this.onAdd});

  @override
  State<_AutoDetectTab> createState() => _AutoDetectTabState();
}

class _AutoDetectTabState extends State<_AutoDetectTab> {
  final urlCtrl = TextEditingController();
  final nameCtrl = TextEditingController();
  CustomSource? preview;

  void _detect(String v) {
    if (v.trim().length < 4) {
      setState(() => preview = null);
      return;
    }
    try {
      setState(() => preview = AbyssalEngine.smartDetectSource(v, customName: nameCtrl.text.trim()));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Pega cualquier enlace y Abyssal lo autoconfigura:', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        TextField(
          controller: urlCtrl,
          onChanged: _detect,
          decoration: const InputDecoration(labelText: 'URL o enlace', hintText: 'https://...', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: nameCtrl,
          onChanged: (_) => _detect(urlCtrl.text),
          decoration: const InputDecoration(labelText: 'Nombre (opcional)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        if (preview != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.greenAccent),
              title: Text(preview!.name),
              subtitle: Text('Tipo: ${preview!.type.name} • Ruta: ${preview!.feedEndpoint}'),
            ),
          ),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: preview == null ? null : () => widget.onAdd(preview!),
          icon: const Icon(Icons.bolt),
          label: const Text('Añadir al Para Ti'),
        ),
      ],
    );
  }
}

class PortalWebScreen extends StatefulWidget {
  final String initialUrl;
  final String title;
  final VoidCallback? onConfirm;

  const PortalWebScreen({super.key, required this.initialUrl, required this.title, this.onConfirm});

  @override
  State<PortalWebScreen> createState() => _PortalWebScreenState();
}

class _PortalWebScreenState extends State<PortalWebScreen> {
  late final WebViewController controller;
  bool loading = true;
  String? errorText;

  @override
  void initState() {
    super.initState();
    final webCtrl = WebViewController.fromPlatformCreationParams(const PlatformWebViewControllerCreationParams());
    if (webCtrl.platform is AndroidWebViewController) {
      (webCtrl.platform as AndroidWebViewController).setMediaPlaybackRequiresUserGesture(false);
    }

    webCtrl
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36')
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() { loading = true; errorText = null; });
          },
          onPageFinished: (_) {
            if (mounted) setState(() => loading = false);
          },
          onWebResourceError: (err) {
            if (err.isForMainFrame == true && mounted) {
              setState(() { loading = false; errorText = '${err.description} (${err.errorCode})'; });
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
              setState(() => errorText = null);
              controller.reload();
            },
          ),
          if (widget.onConfirm != null)
            TextButton(
              onPressed: () {
                widget.onConfirm!();
                Navigator.pop(context);
              },
              child: const Text('Listo'),
            ),
        ],
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: controller),
          if (loading) const LinearProgressIndicator(),
          if (errorText != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.warning_amber_rounded, size: 42, color: Colors.amberAccent),
                    const SizedBox(height: 8),
                    Text(errorText!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () {
                        setState(() => errorText = null);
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

class CosmicBackdrop extends StatefulWidget {
  final Color accent;
  final Widget child;
  const CosmicBackdrop({super.key, required this.accent, required this.child});

  @override
  State<CosmicBackdrop> createState() => _CosmicBackdropState();
}

class _CosmicBackdropState extends State<CosmicBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController ctrl;

  @override
  void initState() {
    super.initState();
    ctrl = AnimationController(vsync: this, duration: const Duration(seconds: 9))..repeat();
  }

  @override
  void dispose() {
    ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (_, __) {
        final angle = ctrl.value * 2 * math.pi;
        return Container(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(math.cos(angle) * 0.45, math.sin(angle) * 0.45),
              radius: 1.25,
              colors: [
                widget.accent.withOpacity(0.24),
                const Color(0xFF0E101A),
                const Color(0xFF090A0F),
              ],
            ),
          ),
          child: widget.child,
        );
      },
    );
  }
}
