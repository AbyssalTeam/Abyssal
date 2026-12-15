// Esta version fue optimizada en exclusiva por: Gemini AI
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';

void main() {
  runApp(const OmniFeedApp());
}

class CustomSource {
  final String id;
  final String name;
  final String baseUrl;
  final String feedEndpoint;
  final String itemSelector;
  final String titleSelector;
  final String thumbSelector;
  final String linkSelector;
  bool enabled;

  CustomSource({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.feedEndpoint,
    required this.itemSelector,
    required this.titleSelector,
    required this.thumbSelector,
    required this.linkSelector,
    this.enabled = true,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'feedEndpoint': feedEndpoint,
        'itemSelector': itemSelector,
        'titleSelector': titleSelector,
        'thumbSelector': thumbSelector,
        'linkSelector': linkSelector,
        'enabled': enabled,
      };

  factory CustomSource.fromJson(Map<String, dynamic> j) => CustomSource(
        id: j['id'] ?? '',
        name: j['name'] ?? 'Fuente',
        baseUrl: j['baseUrl'] ?? '',
        feedEndpoint: j['feedEndpoint'] ?? '/',
        itemSelector: j['itemSelector'] ?? 'article',
        titleSelector: j['titleSelector'] ?? 'h2',
        thumbSelector: j['thumbSelector'] ?? 'img',
        linkSelector: j['linkSelector'] ?? 'a',
        enabled: j['enabled'] ?? true,
      );
}

class FeedItem {
  final String id;
  final String sourceName;
  final String title;
  final String thumbnailUrl;
  final String contentUrl;
  String? localPath;
  bool inVault;

  FeedItem({
    required this.id,
    required this.sourceName,
    required this.title,
    required this.thumbnailUrl,
    required this.contentUrl,
    this.localPath,
    this.inVault = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceName': sourceName,
        'title': title,
        'thumbnailUrl': thumbnailUrl,
        'contentUrl': contentUrl,
        'localPath': localPath,
        'inVault': inVault,
      };

  factory FeedItem.fromJson(Map<String, dynamic> j) => FeedItem(
        id: j['id'] ?? '',
        sourceName: j['sourceName'] ?? '',
        title: j['title'] ?? '',
        thumbnailUrl: j['thumbnailUrl'] ?? '',
        contentUrl: j['contentUrl'] ?? '',
        localPath: j['localPath'],
        inVault: j['inVault'] ?? false,
      );
}

class OmniFeedApp extends StatefulWidget {
  const OmniFeedApp({super.key});

  @override
  State<OmniFeedApp> createState() => _OmniFeedAppState();
}

class _OmniFeedAppState extends State<OmniFeedApp> {
  int gridColumns = 2;
  bool blurThumbnails = false;
  bool autoCacheOnWifi = true;
  int maxWifiPreload = 15;

  List<CustomSource> sources = [
    CustomSource(
      id: 'demo_1',
      name: 'Ejemplo Noticias/Galería',
      baseUrl: 'https://example.com',
      feedEndpoint: '/',
      itemSelector: 'div',
      titleSelector: 'h1',
      thumbSelector: 'img',
      linkSelector: 'a',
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
      gridColumns = prefs.getInt('gridColumns') ?? 2;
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

  Future<void> refreshFeed() async {
    setState(() {
      loading = true;
      statusMessage = 'Comprobando conexión...';
    });

    final conn = await Connectivity().checkConnectivity();
    final online = !conn.contains(ConnectivityResult.none);
    final onWifi = conn.contains(ConnectivityResult.wifi);

    if (!online) {
      setState(() {
        loading = false;
        statusMessage = 'Sin conexión: mostrando contenido local';
      });
      return;
    }

    List<FeedItem> gathered = [];
    for (final src in sources.where((s) => s.enabled)) {
      try {
        final url = Uri.parse('${src.baseUrl}${src.feedEndpoint}');
        final res = await http.get(url, headers: {'User-Agent': 'Mozilla/5.0'}).timeout(const Duration(seconds: 12));
        if (res.statusCode == 200) {
          final doc = html_parser.parse(res.body);
          final nodes = doc.querySelectorAll(src.itemSelector);
          for (final n in nodes.take(25)) {
            final title = n.querySelector(src.titleSelector)?.text.trim() ?? 'Sin título';
            final rawThumb = n.querySelector(src.thumbSelector)?.attributes['src'] ?? '';
            final rawLink = n.querySelector(src.linkSelector)?.attributes['href'] ?? '';
            if (rawLink.isNotEmpty) {
              final fullThumb = rawThumb.startsWith('http')
                  ? rawThumb
                  : (rawThumb.isEmpty ? '' : '${src.baseUrl}${rawThumb.startsWith('/') ? '' : '/'}$rawThumb');
              final fullLink = rawLink.startsWith('http')
                  ? rawLink
                  : '${src.baseUrl}${rawLink.startsWith('/') ? '' : '/'}$rawLink';
              final id = '${src.id}_${fullLink.hashCode}';
              final existing = feedItems.where((x) => x.id == id).firstOrNull;
              gathered.add(FeedItem(
                id: id,
                sourceName: src.name,
                title: title.isEmpty ? 'Elemento sin título' : title,
                thumbnailUrl: fullThumb,
                contentUrl: fullLink,
                localPath: existing?.localPath,
                inVault: existing?.inVault ?? false,
              ));
            }
          }
        }
      } catch (_) {}
    }

    // Conserva los guardados en bóveda aunque no aparezcan en el scrape actual
    final vaultOnly = feedItems.where((x) => x.inVault && !gathered.any((g) => g.id == x.id)).toList();
    gathered.shuffle();

    setState(() {
      feedItems = [...vaultOnly, ...gathered];
      loading = false;
      statusMessage = onWifi ? 'Conectado por Wi-Fi' : 'Conectado';
    });

    await _savePreferences();

    if (autoCacheOnWifi && onWifi) {
      _runWifiFeedCache();
    }
  }

  // Sistema Offline 1: Caché automática en Wi-Fi para el Feed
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

  // Sistema Offline 2: Guardado manual permanente en Bóveda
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
      // Guarda también snapshot HTML/enlace para consulta offline
      final metaFile = File('${vaultDir.path}/${item.id}.txt');
      await metaFile.writeAsString('Título: ${item.title}\nFuente: ${item.sourceName}\nURL: ${item.contentUrl}');
      setState(() => item.inVault = true);
      await _savePreferences();
    } catch (_) {}
  }

  Future<void> _exportJson(BuildContext ctx) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/omnifeed_export_${DateTime.now().millisecondsSinceEpoch}.json');
    final payload = {
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': {
        'gridColumns': gridColumns,
        'blurThumbnails': blurThumbnails,
        'autoCacheOnWifi': autoCacheOnWifi,
        'maxWifiPreload': maxWifiPreload,
      },
      'sources': sources.map((s) => s.toJson()).toList(),
      'vaultItems': feedItems.where((i) => i.inVault).map((i) => i.toJson()).toList(),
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
      if (data['vaultItems'] != null) {
        final importedVault = (data['vaultItems'] as List).map((e) => FeedItem.fromJson(e)).toList();
        for (final v in importedVault) {
          v.inVault = true;
          if (!feedItems.any((existing) => existing.id == v.id)) {
            feedItems.insert(0, v);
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
      ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Configuración y bóveda importadas')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: HomeTabs(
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

class HomeTabs extends StatefulWidget {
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
  final Function(List<CustomSource>) onSourcesChanged;
  final Function(int, bool, bool, int) onSettingsChanged;
  final Function(BuildContext) onExport;
  final Function(BuildContext) onImport;

  const HomeTabs({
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
    required this.onSourcesChanged,
    required this.onSettingsChanged,
    required this.onExport,
    required this.onImport,
  });

  @override
  State<HomeTabs> createState() => _HomeTabsState();
}

class _HomeTabsState extends State<HomeTabs> {
  int index = 0;

  void _openAddSourceDialog() {
    final nameCtrl = TextEditingController();
    final baseCtrl = TextEditingController(text: 'https://');
    final endCtrl = TextEditingController(text: '/');
    final itemCtrl = TextEditingController(text: 'article');
    final titleCtrl = TextEditingController(text: 'h2');
    final thumbCtrl = TextEditingController(text: 'img');
    final linkCtrl = TextEditingController(text: 'a');

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Nueva fuente personalizada'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Nombre')),
              TextField(controller: baseCtrl, decoration: const InputDecoration(labelText: 'URL base')),
              TextField(controller: endCtrl, decoration: const InputDecoration(labelText: 'Ruta del feed (ej. /)')),
              TextField(controller: itemCtrl, decoration: const InputDecoration(labelText: 'Selector ítem (CSS)')),
              TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'Selector título')),
              TextField(controller: thumbCtrl, decoration: const InputDecoration(labelText: 'Selector imagen')),
              TextField(controller: linkCtrl, decoration: const InputDecoration(labelText: 'Selector enlace')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () {
              if (nameCtrl.text.trim().isNotEmpty && baseCtrl.text.trim().startsWith('http')) {
                final updated = [
                  ...widget.sources,
                  CustomSource(
                    id: DateTime.now().millisecondsSinceEpoch.toString(),
                    name: nameCtrl.text.trim(),
                    baseUrl: baseCtrl.text.trim(),
                    feedEndpoint: endCtrl.text.trim().isEmpty ? '/' : endCtrl.text.trim(),
                    itemSelector: itemCtrl.text.trim().isEmpty ? 'article' : itemCtrl.text.trim(),
                    titleSelector: titleCtrl.text.trim().isEmpty ? 'h2' : titleCtrl.text.trim(),
                    thumbSelector: thumbCtrl.text.trim().isEmpty ? 'img' : thumbCtrl.text.trim(),
                    linkSelector: linkCtrl.text.trim().isEmpty ? 'a' : linkCtrl.text.trim(),
                  ),
                ];
                widget.onSourcesChanged(updated);
              }
              Navigator.pop(context);
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vaultList = widget.feedItems.where((i) => i.inVault).toList();

    final pages = [
      // Pestaña 0: Feed combinado
      RefreshIndicator(
        onRefresh: () async => widget.onRefresh(),
        child: widget.feedItems.isEmpty
            ? ListView(
                children: const [
                  SizedBox(height: 120),
                  Center(child: Text('Sin elementos aún. Añade fuentes o desliza para actualizar.')),
                ],
              )
            : GridView.builder(
                padding: const EdgeInsets.all(8),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: widget.gridColumns,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                  childAspectRatio: 0.78,
                ),
                itemCount: widget.feedItems.length,
                itemBuilder: (_, i) {
                  final item = widget.feedItems[i];
                  return Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: ColorFiltered(
                            colorFilter: widget.blurThumbnails
                                ? const ColorFilter.mode(Colors.black54, BlendMode.darken)
                                : const ColorFilter.mode(Colors.transparent, BlendMode.dst),
                            child: item.localPath != null && File(item.localPath!).existsSync()
                                ? Image.file(File(item.localPath!), fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image))
                                : (item.thumbnailUrl.isNotEmpty
                                    ? Image.network(item.thumbnailUrl, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.image_not_supported))
                                    : const Center(child: Icon(Icons.public))),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: Text(item.sourceName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Colors.grey)),
                            ),
                            IconButton(
                              icon: Icon(item.inVault ? Icons.bookmark : Icons.bookmark_border, size: 20),
                              onPressed: () => widget.onToggleVault(item),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),

      // Pestaña 1: Bóveda manual offline
      vaultList.isEmpty
          ? const Center(child: Text('Tu bóveda offline está vacía. Guarda elementos desde el Feed.'))
          : ListView.builder(
              itemCount: vaultList.length,
              itemBuilder: (_, i) {
                final v = vaultList[i];
                return ListTile(
                  leading: const Icon(Icons.lock),
                  title: Text(v.title),
                  subtitle: Text('${v.sourceName} • ${v.contentUrl}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => widget.onToggleVault(v),
                  ),
                );
              },
            ),

      // Pestaña 2: Fuentes y Configuración
      ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Fuentes conectadas', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              FilledButton.icon(onPressed: _openAddSourceDialog, icon: const Icon(Icons.add), label: const Text('Añadir')),
            ],
          ),
          const SizedBox(height: 8),
          ...widget.sources.map((s) => SwitchListTile(
                title: Text(s.name),
                subtitle: Text('${s.baseUrl}${s.feedEndpoint}'),
                value: s.enabled,
                onChanged: (val) {
                  s.enabled = val;
                  widget.onSourcesChanged([...widget.sources]);
                },
              )),
          const Divider(height: 28),
          const Text('Doble sistema Offline & Apariencia', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          SwitchListTile(
            title: const Text('Caché de Feed automática en Wi-Fi'),
            value: widget.autoCacheOnWifi,
            onChanged: (v) => widget.onSettingsChanged(widget.gridColumns, widget.blurThumbnails, v, widget.maxWifiPreload),
          ),
          ListTile(
            title: Text('Máximo precarga Wi-Fi: ${widget.maxWifiPreload}'),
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
              max: 4,
              divisions: 3,
              value: widget.gridColumns.toDouble(),
              onChanged: (v) => widget.onSettingsChanged(v.toInt(), widget.blurThumbnails, widget.autoCacheOnWifi, widget.maxWifiPreload),
            ),
          ),
          const Divider(height: 28),
          const Text('Respaldo / Portabilidad (Archivo / Nube)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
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
            const Text('OmniFeed Local'),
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
      body: pages[index],
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) => setState(() => index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dynamic_feed), label: 'Feed'),
          NavigationDestination(icon: Icon(Icons.inventory_2), label: 'Bóveda'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'Ajustes'),
        ],
      ),
    );
  }
}
