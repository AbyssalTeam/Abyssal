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

void main() {
  runApp(const AbyssalLabApp());
}

enum LabParserType { auto, redditJson, youtubeRss, htmlCustom }

class LabSource {
  final String id;
  final String name;
  final String url;
  final LabParserType parserType;
  final String itemSelector;
  final String titleSelector;
  final String linkSelector;
  final String imgSelector;
  bool enabled;

  LabSource({
    required this.id,
    required this.name,
    required this.url,
    required this.parserType,
    this.itemSelector = 'article, .post, .item, li, div',
    this.titleSelector = 'h1, h2, h3, a',
    this.linkSelector = 'a[href]',
    this.imgSelector = 'img',
    this.enabled = true,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'parserType': parserType.name,
        'itemSelector': itemSelector,
        'titleSelector': titleSelector,
        'linkSelector': linkSelector,
        'imgSelector': imgSelector,
        'enabled': enabled,
      };

  factory LabSource.fromJson(Map<String, dynamic> j) => LabSource(
        id: j['id'] ?? '',
        name: j['name'] ?? 'Fuente',
        url: j['url'] ?? '',
        parserType: LabParserType.values.firstWhere(
          (e) => e.name == j['parserType'],
          orElse: () => LabParserType.auto,
        ),
        itemSelector: j['itemSelector'] ?? 'article, .post, .item, li',
        titleSelector: j['titleSelector'] ?? 'h1, h2, h3, a',
        linkSelector: j['linkSelector'] ?? 'a[href]',
        imgSelector: j['imgSelector'] ?? 'img',
        enabled: j['enabled'] ?? true,
      );
}

class LabItem {
  final String id;
  final String sourceName;
  final String title;
  final String url;
  final String imgUrl;
  String? localCachePath;
  bool inVault;

  LabItem({
    required this.id,
    required this.sourceName,
    required this.title,
    required this.url,
    required this.imgUrl,
    this.localCachePath,
    this.inVault = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceName': sourceName,
        'title': title,
        'url': url,
        'imgUrl': imgUrl,
        'localCachePath': localCachePath,
        'inVault': inVault,
      };

  factory LabItem.fromJson(Map<String, dynamic> j) => LabItem(
        id: j['id'] ?? '',
        sourceName: j['sourceName'] ?? '',
        title: j['title'] ?? '',
        url: j['url'] ?? '',
        imgUrl: j['imgUrl'] ?? '',
        localCachePath: j['localCachePath'],
        inVault: j['inVault'] ?? false,
      );
}

class AbyssalLabApp extends StatefulWidget {
  const AbyssalLabApp({super.key});

  @override
  State<AbyssalLabApp> createState() => _AbyssalLabAppState();
}

class _AbyssalLabAppState extends State<AbyssalLabApp> {
  List<LabSource> sources = [
    LabSource(
      id: 's_reddit',
      name: 'Reddit Popular',
      url: 'https://www.reddit.com/r/popular.json',
      parserType: LabParserType.redditJson,
    ),
  ];
  List<LabItem> items = [];
  List<String> logs = ['Lab iniciado.'];
  bool busy = false;
  bool offlineMode = false;
  bool wifiCacheEnabled = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _log(String msg) {
    setState(() {
      logs.insert(0, '[${DateTime.now().toIso8601String().substring(11, 19)}] $msg');
      if (logs.length > 80) logs.removeLast();
    });
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    setState(() {
      wifiCacheEnabled = p.getBool('lab_wifi_cache') ?? true;
      final sRaw = p.getString('lab_sources');
      if (sRaw != null) {
        sources = (jsonDecode(sRaw) as List).map((e) => LabSource.fromJson(e)).toList();
      }
      final iRaw = p.getString('lab_items');
      if (iRaw != null) {
        items = (jsonDecode(iRaw) as List).map((e) => LabItem.fromJson(e)).toList();
      }
    });
    await runFetch();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('lab_wifi_cache', wifiCacheEnabled);
    await p.setString('lab_sources', jsonEncode(sources.map((e) => e.toJson()).toList()));
    await p.setString('lab_items', jsonEncode(items.map((e) => e.toJson()).toList()));
  }

  // Detecta el tipo según el link ingresado
  static LabSource buildFromUrl(String raw, {String? customName, LabParserType? forceType}) {
    var u = raw.trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'https://$u';
    final uri = Uri.parse(u);
    var type = forceType ?? LabParserType.auto;

    if (type == LabParserType.auto) {
      if (uri.host.contains('reddit.com')) {
        type = LabParserType.redditJson;
        if (!uri.path.endsWith('.json')) {
          final p = uri.path.isEmpty ? '/r/popular.json' : '${uri.path.replaceAll(RegExp(r'/$'), '')}.json';
          u = 'https://www.reddit.com$p';
        }
      } else if (u.contains('feeds/videos.xml') || u.contains('.xml') || u.contains('/rss') || u.contains('/feed')) {
        type = LabParserType.youtubeRss;
      } else {
        type = LabParserType.htmlCustom;
      }
    }

    return LabSource(
      id: 'lab_${DateTime.now().millisecondsSinceEpoch}',
      name: (customName == null || customName.trim().isEmpty) ? uri.host : customName.trim(),
      url: u,
      parserType: type,
    );
  }

  Future<void> runFetch() async {
    setState(() => busy = true);
    final conn = await Connectivity().checkConnectivity();
    final hasNet = !conn.contains(ConnectivityResult.none);
    final onWifi = conn.contains(ConnectivityResult.wifi);

    if (!hasNet) {
      setState(() {
        busy = false;
        offlineMode = true;
      });
      _log('Sin red: mostrando solo items con archivo local/bóveda.');
      return;
    }

    setState(() => offlineMode = false);
    final List<LabItem> extracted = [];

    for (final s in sources.where((x) => x.enabled)) {
      _log('Consultando ${s.name} (${s.parserType.name}) -> ${s.url}');
      try {
        final res = await http.get(
          Uri.parse(s.url),
          headers: {'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/126.0 Mobile Safari/537.36'},
        ).timeout(const Duration(seconds: 12));

        _log('HTTP ${res.statusCode} en ${s.name} (${res.bodyBytes.length} bytes)');
        if (res.statusCode != 200) continue;

        if (s.parserType == LabParserType.redditJson) {
          final jsonMap = jsonDecode(res.body);
          final children = (jsonMap['data']?['children'] as List?) ?? [];
          for (final c in children.take(25)) {
            final d = c['data'];
            if (d == null) continue;
            final title = (d['title'] ?? '').toString().trim();
            final link = 'https://www.reddit.com${d['permalink'] ?? ''}';
            var img = (d['url_overridden_by_dest'] ?? '').toString();
            if (!img.endsWith('.jpg') && !img.endsWith('.png') && !img.endsWith('.webp')) {
              final t = (d['thumbnail'] ?? '').toString();
              img = t.startsWith('http') ? t : '';
            }
            if (title.isNotEmpty) {
              final id = '${s.id}_${link.hashCode}';
              final prev = items.where((x) => x.id == id).firstOrNull;
              extracted.add(LabItem(
                id: id,
                sourceName: s.name,
                title: title,
                url: link,
                imgUrl: img,
                localCachePath: prev?.localCachePath,
                inVault: prev?.inVault ?? false,
              ));
            }
          }
        } else if (s.parserType == LabParserType.youtubeRss) {
          final doc = xml.XmlDocument.parse(res.body);
          final entries = doc.findAllElements('entry');
          for (final e in entries.take(25)) {
            final title = e.findElements('title').firstOrNull?.innerText.trim() ?? '';
            final link = e.findElements('link').firstOrNull?.getAttribute('href') ?? '';
            final img = e.findElements('media:thumbnail').firstOrNull?.getAttribute('url') ?? '';
            if (title.isNotEmpty && link.isNotEmpty) {
              final id = '${s.id}_${link.hashCode}';
              final prev = items.where((x) => x.id == id).firstOrNull;
              extracted.add(LabItem(
                id: id,
                sourceName: s.name,
                title: title,
                url: link,
                imgUrl: img,
                localCachePath: prev?.localCachePath,
                inVault: prev?.inVault ?? false,
              ));
            }
          }
        } else {
          final doc = html_parser.parse(res.body);
          final baseUri = Uri.parse(s.url);
          final nodes = doc.querySelectorAll(s.itemSelector);
          for (final n in nodes.take(30)) {
            final a = n.querySelector(s.linkSelector);
            final rawHref = a?.attributes['href'] ?? '';
            if (rawHref.isEmpty || rawHref.startsWith('#') || rawHref.startsWith('javascript:')) continue;

            final tNode = n.querySelector(s.titleSelector);
            final title = (tNode?.text.trim().isNotEmpty == true ? tNode!.text.trim() : (a?.attributes['title'] ?? '')).trim();
            if (title.isEmpty) continue;

            final imgNode = n.querySelector(s.imgSelector);
            final rawImg = imgNode?.attributes['data-src'] ??
                imgNode?.attributes['data-lazy-src'] ??
                imgNode?.attributes['src'] ??
                '';

            final resolvedUrl = baseUri.resolve(rawHref).toString();
            final resolvedImg = rawImg.isEmpty ? '' : baseUri.resolve(rawImg).toString();
            final id = '${s.id}_${resolvedUrl.hashCode}';
            final prev = items.where((x) => x.id == id).firstOrNull;

            extracted.add(LabItem(
              id: id,
              sourceName: s.name,
              title: title,
              url: resolvedUrl,
              imgUrl: resolvedImg,
              localCachePath: prev?.localCachePath,
              inVault: prev?.inVault ?? false,
            ));
          }
        }
        _log('Extraídos en ${s.name}: ${extracted.where((e) => e.sourceName == s.name).length}');
      } catch (err) {
        _log('Error en ${s.name}: $err');
      }
    }

    final keptVault = items.where((x) => x.inVault && !extracted.any((e) => e.id == x.id)).toList();
    extracted.shuffle();

    setState(() {
      items = [...keptVault, ...extracted];
      busy = false;
    });
    await _save();

    if (wifiCacheEnabled && onWifi) {
      await _cacheWifiItems(limit: 12);
    }
  }

  Future<void> _cacheWifiItems({required int limit}) async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/lab_wifi_cache');
    if (!await dir.exists()) await dir.create(recursive: true);

    int saved = 0;
    for (final it in items) {
      if (saved >= limit) break;
      if (it.localCachePath != null || it.imgUrl.isEmpty) continue;
      try {
        final r = await http.get(Uri.parse(it.imgUrl)).timeout(const Duration(seconds: 8));
        if (r.statusCode == 200) {
          final f = File('${dir.path}/${it.id}.img');
          await f.writeAsBytes(r.bodyBytes);
          it.localCachePath = f.path;
          saved++;
        }
      } catch (_) {}
    }
    _log('Caché Wi-Fi guardó $saved miniaturas.');
    await _save();
    if (mounted) setState(() {});
  }

  Future<void> _toggleVault(LabItem it) async {
    if (it.inVault) {
      setState(() => it.inVault = false);
      await _save();
      _log('Quitado de Bóveda: ${it.title}');
      return;
    }

    final docDir = await getApplicationDocumentsDirectory();
    final vaultDir = Directory('${docDir.path}/lab_vault');
    if (!await vaultDir.exists()) await vaultDir.create(recursive: true);

    try {
      if (it.imgUrl.isNotEmpty) {
        final r = await http.get(Uri.parse(it.imgUrl)).timeout(const Duration(seconds: 12));
        if (r.statusCode == 200) {
          final f = File('${vaultDir.path}/${it.id}.img');
          await f.writeAsBytes(r.bodyBytes);
          it.localCachePath = f.path;
        }
      }
      final meta = File('${vaultDir.path}/${it.id}.txt');
      await meta.writeAsString('${it.title}\n${it.url}\n${it.sourceName}');
    } catch (_) {}

    setState(() => it.inVault = true);
    await _save();
    _log('Guardado en Bóveda: ${it.title}');
  }

  Future<void> _exportBackup() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/abyssal_lab_${DateTime.now().millisecondsSinceEpoch}.json');
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert({
      'sources': sources.map((e) => e.toJson()).toList(),
      'vault': items.where((e) => e.inVault).map((e) => e.toJson()).toList(),
    }));
    _log('Exportado JSON en: ${file.path}');
  }

  Future<void> _importBackup() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (res == null || res.files.single.path == null) return;
    final data = jsonDecode(await File(res.files.single.path!).readAsString()) as Map<String, dynamic>;
    setState(() {
      if (data['sources'] != null) {
        sources = (data['sources'] as List).map((e) => LabSource.fromJson(e)).toList();
      }
      if (data['vault'] != null) {
        for (final raw in (data['vault'] as List)) {
          final v = LabItem.fromJson(raw)..inVault = true;
          if (!items.any((x) => x.id == v.id)) items.insert(0, v);
        }
      }
    });
    await _save();
    _log('Importado JSON correctamente.');
  }

  @override
  Widget build(BuildContext context) {
    // Colores planos intencionalmente básicos para fase de pruebas
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF1F1F1F), elevation: 0),
        cardColor: const Color(0xFF1E1E1E),
      ),
      home: LabShell(
        sources: sources,
        items: items,
        logs: logs,
        busy: busy,
        offlineMode: offlineMode,
        wifiCacheEnabled: wifiCacheEnabled,
        onRefresh: runFetch,
        onToggleVault: _toggleVault,
        onAddSource: (src) async {
          setState(() => sources.add(src));
          await _save();
          _log('Añadida fuente: ${src.name} (${src.url})');
          await runFetch();
        },
        onDeleteSource: (id) async {
          setState(() => sources.removeWhere((s) => s.id == id));
          await _save();
          _log('Eliminada fuente id=$id');
        },
        onToggleSource: (s, val) async {
          setState(() => s.enabled = val);
          await _save();
        },
        onToggleWifiCache: (val) async {
          setState(() => wifiCacheEnabled = val);
          await _save();
        },
        onExport: _exportBackup,
        onImport: _importBackup,
      ),
    );
  }
}

class LabShell extends StatefulWidget {
  final List<LabSource> sources;
  final List<LabItem> items;
  final List<String> logs;
  final bool busy;
  final bool offlineMode;
  final bool wifiCacheEnabled;
  final VoidCallback onRefresh;
  final Function(LabItem) onToggleVault;
  final Function(LabSource) onAddSource;
  final Function(String) onDeleteSource;
  final Function(LabSource, bool) onToggleSource;
  final Function(bool) onToggleWifiCache;
  final VoidCallback onExport;
  final VoidCallback onImport;

  const LabShell({
    super.key,
    required this.sources,
    required this.items,
    required this.logs,
    required this.busy,
    required this.offlineMode,
    required this.wifiCacheEnabled,
    required this.onRefresh,
    required this.onToggleVault,
    required this.onAddSource,
    required this.onDeleteSource,
    required this.onToggleSource,
    required this.onToggleWifiCache,
    required this.onExport,
    required this.onImport,
  });

  @override
  State<LabShell> createState() => _LabShellState();
}

class _LabShellState extends State<LabShell> {
  int tab = 0;

  void _showAddDialog() {
    final urlCtrl = TextEditingController(text: 'https://');
    final nameCtrl = TextEditingController();
    final itemSelCtrl = TextEditingController(text: 'article, .post, .item, li');
    final titleSelCtrl = TextEditingController(text: 'h1, h2, h3, a');
    final linkSelCtrl = TextEditingController(text: 'a[href]');
    final imgSelCtrl = TextEditingController(text: 'img');
    LabParserType selectedType = LabParserType.auto;

    showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: const Color(0xFF222222),
          title: const Text('Añadir fuente de prueba'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: urlCtrl, decoration: const InputDecoration(labelText: 'URL')),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre (opcional)')),
                DropdownButton<LabParserType>(
                  isExpanded: true,
                  value: selectedType,
                  items: LabParserType.values
                      .map((t) => DropdownMenuItem(value: t, child: Text('Parser: ${t.name}')))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setD(() => selectedType = v);
                  },
                ),
                TextField(controller: itemSelCtrl, decoration: const InputDecoration(labelText: 'Selector item')),
                TextField(controller: titleSelCtrl, decoration: const InputDecoration(labelText: 'Selector título')),
                TextField(controller: linkSelCtrl, decoration: const InputDecoration(labelText: 'Selector link')),
                TextField(controller: imgSelCtrl, decoration: const InputDecoration(labelText: 'Selector img')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () {
                if (urlCtrl.text.trim().length > 4) {
                  final base = _AbyssalLabAppState.buildFromUrl(
                    urlCtrl.text,
                    customName: nameCtrl.text,
                    forceType: selectedType,
                  );
                  widget.onAddSource(LabSource(
                    id: base.id,
                    name: base.name,
                    url: base.url,
                    parserType: base.parserType,
                    itemSelector: itemSelCtrl.text.trim().isEmpty ? 'article, .post, .item, li' : itemSelCtrl.text.trim(),
                    titleSelector: titleSelCtrl.text.trim().isEmpty ? 'h1, h2, h3, a' : titleSelCtrl.text.trim(),
                    linkSelector: linkSelCtrl.text.trim().isEmpty ? 'a[href]' : linkSelCtrl.text.trim(),
                    imgSelector: imgSelCtrl.text.trim().isEmpty ? 'img' : imgSelCtrl.text.trim(),
                  ));
                }
                Navigator.pop(ctx);
              },
              child: const Text('Agregar'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visibleFeed = widget.offlineMode
        ? widget.items.where((i) => i.localCachePath != null || i.inVault).toList()
        : widget.items;
    final vaultItems = widget.items.where((i) => i.inVault).toList();

    final screens = [
      // 0: FEED PLANO (Sin categorías)
      ListView.builder(
        itemCount: visibleFeed.length,
        itemBuilder: (_, i) {
          final it = visibleFeed[i];
          return Container(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            color: const Color(0xFF1E1E1E),
            child: ListTile(
              leading: it.localCachePath != null && File(it.localCachePath!).existsSync()
                  ? Image.file(File(it.localCachePath!), width: 54, height: 54, fit: BoxFit.cover)
                  : (it.imgUrl.isNotEmpty
                      ? Image.network(it.imgUrl, width: 54, height: 54, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image))
                      : const Icon(Icons.article)),
              title: Text(it.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${it.sourceName} • ${it.url}', maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: Icon(it.inVault ? Icons.bookmark : Icons.bookmark_border, color: Colors.amber),
                onPressed: () => widget.onToggleVault(it),
              ),
            ),
          );
        },
      ),

      // 1: BÓVEDA MANUAL
      ListView.builder(
        itemCount: vaultItems.length,
        itemBuilder: (_, i) {
          final v = vaultItems[i];
          return Container(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            color: const Color(0xFF1E1E1E),
            child: ListTile(
              title: Text(v.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${v.sourceName} • ${v.url}', maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.delete),
                onPressed: () => widget.onToggleVault(v),
              ),
            ),
          );
        },
      ),

      // 2: FUENTES, LOGS Y JSON
      ListView(
        padding: const EdgeInsets.all(10),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Fuentes (Borrar / Activar)', style: TextStyle(fontWeight: FontWeight.bold)),
              ElevatedButton(onPressed: _showAddDialog, child: const Text('+ Nueva URL')),
            ],
          ),
          ...widget.sources.map((s) => Container(
                margin: const EdgeInsets.only(top: 6),
                color: const Color(0xFF1E1E1E),
                child: ListTile(
                  title: Text(s.name),
                  subtitle: Text('${s.parserType.name} • ${s.url}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(value: s.enabled, onChanged: (v) => widget.onToggleSource(s, v)),
                      IconButton(
                        icon: const Icon(Icons.delete_forever, color: Colors.red),
                        onPressed: () => widget.onDeleteSource(s.id),
                      ),
                    ],
                  ),
                ),
              )),
          const SizedBox(height: 14),
          SwitchListTile(
            tileColor: const Color(0xFF1E1E1E),
            title: const Text('Caché automática de Feed en Wi-Fi'),
            value: widget.wifiCacheEnabled,
            onChanged: widget.onToggleWifiCache,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: ElevatedButton(onPressed: widget.onExport, child: const Text('Exportar JSON'))),
              const SizedBox(width: 8),
              Expanded(child: ElevatedButton(onPressed: widget.onImport, child: const Text('Importar JSON'))),
            ],
          ),
          const SizedBox(height: 16),
          const Text('Log de Diagnóstico', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Container(
            color: Colors.black,
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: widget.logs.map((l) => Text(l, style: const TextStyle(fontSize: 11, color: Colors.greenAccent))).toList(),
            ),
          ),
        ],
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.offlineMode ? 'Abyssal LAB [OFFLINE]' : 'Abyssal LAB [ONLINE]'),
        actions: [
          if (widget.busy)
            const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2))
          else
            IconButton(icon: const Icon(Icons.refresh), onPressed: widget.onRefresh),
        ],
      ),
      body: screens[tab],
      bottomNavigationBar: BottomNavigationBar(
        backgroundColor: const Color(0xFF1F1F1F),
        selectedItemColor: Colors.white,
        unselectedItemColor: Colors.grey,
        currentIndex: tab,
        onTap: (i) => setState(() => tab = i),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.list), label: 'Feed Plano'),
          BottomNavigationBarItem(icon: Icon(Icons.save), label: 'Bóveda'),
          BottomNavigationBarItem(icon: Icon(Icons.bug_report), label: 'Fuentes/Log'),
        ],
      ),
    );
  }
}
