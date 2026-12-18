// ABYSSAL — App unificada sobre AbyssalEngine (EngineHost)
import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:abyssal/bridge/engine_host.dart';
import 'package:abyssal/engine.dart';
import 'package:abyssal/feed/comic_reader.dart';
import 'package:abyssal/feed/feed_screen.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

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
      i('APP', '=== Nueva sesión ${DateTime.now().toIso8601String()} ===');
      i('APP', 'Archivo de log: ${f.path}');
    } catch (err) {
      e('APP', 'No se pudo abrir el archivo de log: $err');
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

String _clip(Object? o, [int n = 600]) {
  final s = '$o';
  return s.length > n ? '${s.substring(0, n)}…' : s;
}

String _short(String u) => u.length > 110 ? '${u.substring(0, 110)}…' : u;

String _fmtBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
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
    runApp(AbyssalApp(host: host));
  }, (err, st) {
    Log.I.e('ZONE', '$err\n${_clip(st, 500)}');
  });
}

class AbyssalApp extends StatelessWidget {
  final EngineHost host;
  const AbyssalApp({super.key, required this.host});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Abyssal',
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF090A0F),
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6C5CE7), brightness: Brightness.dark),
      ),
      home: Shell(host: host),
    );
  }
}

class Shell extends StatefulWidget {
  final EngineHost host;
  const Shell({super.key, required this.host});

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
    widget.host.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    Log.I.i('APP', 'lifecycle: ${state.name}');
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    return Scaffold(
      body: ListenableBuilder(
        listenable: host,
        builder: (ctx, _) => IndexedStack(
          index: tab,
          children: [
            FeedScreen(host: host, active: tab == 0),
            LibraryView(host: host),
            SourcesView(host: host),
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
      ..setUserAgent(DartIoHttpGateway.defaultUserAgent)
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
//  GUARDADO (Bóveda offline + Me gusta) — conectado a EngineHost
// ════════════════════════════════════════════════════════════════════
class LibraryView extends StatelessWidget {
  final EngineHost host;
  const LibraryView({super.key, required this.host});

  Widget _tile(BuildContext context, AbyssalItem it) {
    final thumb = it.thumbnail;
    final lp = thumb?.localPath;
    final hasLocal = lp != null && File(lp).existsSync();
    final isOffline = it.offline != OfflineState.onlineOnly || hasLocal;
    final isVaulted = it.offline == OfflineState.vaulted;
    final isLiked = host.engine.isLiked(it.id);
    return ListTile(
      leading: SizedBox(
        width: 54,
        height: 54,
        child: hasLocal
            ? Image.file(File(lp), fit: BoxFit.cover)
            : (thumb != null && thumb.url.isNotEmpty
                ? Image.network(thumb.url, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image))
                : const Icon(Icons.article)),
      ),
      title: Text(it.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text('${it.sourceName}${isOffline ? ' · offline' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isLiked)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Quitar me gusta',
              icon: const Icon(Icons.favorite, size: 18, color: Colors.redAccent),
              onPressed: () => host.toggleLike(it),
            ),
          if (isVaulted)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Quitar de Bóveda',
              icon: const Icon(Icons.bookmark, size: 18, color: Colors.amber),
              onPressed: () => host.unvault(it),
            ),
        ],
      ),
      onTap: () {
        if (it.format == ContentFormat.comicChapter || it.format == ContentFormat.gallery) {
          Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ComicReaderScreen(item: it, engine: host.engine)));
        } else {
          Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PortalScreen(url: it.canonicalUrl, title: it.sourceName)));
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final saved = host.vaultedItems;
    final liked = host.likedOnlyItems;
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
//  FUENTES + BACKUP — conectado a EngineHost
// ════════════════════════════════════════════════════════════════════
class SourcesView extends StatelessWidget {
  final EngineHost host;
  const SourcesView({super.key, required this.host});

  IconData _icon(SourceDescriptor s) {
    switch (s.adapterId) {
      case 'atom_youtube':
        return Icons.smart_display;
      case 'rss':
        return Icons.rss_feed;
      case 'html_comics':
        return Icons.menu_book_rounded;
      case 'dynamic':
        return Icons.auto_fix_high;
      case 'json':
        switch ((s.params['profile'] ?? '').toString()) {
          case 'bluesky':
            return Icons.cloud;
          case 'mastodon':
            return Icons.alternate_email;
          case 'lemmy':
            return Icons.forum;
          case 'hn':
            return Icons.newspaper;
          case 'reddit':
            return Icons.chat_bubble;
          default:
            return Icons.data_object;
        }
      default:
        return Icons.hub_outlined;
    }
  }

  Future<void> _add(BuildContext context) async {
    final ctrl = TextEditingController();
    final m = ScaffoldMessenger.of(context);
    try {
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
      final r = await host.addLink(ctrl.text);
      m.hideCurrentSnackBar();
      final msg = r.found
          ? 'Añadido: ${r.descriptor!.name} · ${r.descriptor!.adapterId} · ${r.result!.items.length} items'
          : 'No se detectó contenido: ${r.attempts.map((a) => a.toString()).join(' | ')}';
      m.showSnackBar(SnackBar(content: Text(_clip(msg, 220)), duration: const Duration(seconds: 5)));
    } finally {
      ctrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = ScaffoldMessenger.of(context);
    final vStats = host.engine.vault.stats();
    final cStats = host.engine.tracker.connectorStats;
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
              for (final p in DefaultSources.all())
                ActionChip(
                  avatar: Icon(_icon(p), size: 16),
                  label: Text(p.name, style: const TextStyle(fontSize: 12)),
                  onPressed: () async {
                    final added = await host.addPreset(p);
                    m.showSnackBar(SnackBar(
                      content: Text(added ? 'Preset añadido: ${p.name}' : 'Ya existe: ${p.name}'),
                      duration: const Duration(seconds: 2),
                    ));
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (final s in host.sources)
            Card(
              margin: const EdgeInsets.only(top: 6),
              child: ListTile(
                leading: Icon(_icon(s)),
                title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                isThreeLine: true,
                subtitle: Text(
                  '${s.adapterId}${s.params['profile'] != null ? ' (${s.params['profile']})' : ''}'
                  '${cStats[s.adapterId]?.activeError != null ? ' · ⚠ ${cStats[s.adapterId]!.activeError}' : ''}\n${s.endpoint}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(value: s.enabled, onChanged: (v) => host.setSourceEnabled(s.id, v)),
                    PopupMenuButton<String>(
                      onSelected: (v) async {
                        if (v == 'portal') {
                          Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PortalScreen(url: s.url, title: s.name)));
                        } else if (v == 'test') {
                          final r = await host.testSource(s);
                          m.showSnackBar(SnackBar(content: Text('${s.name}: ${r.items.length} items')));
                        } else if (v == 'delete') {
                          await host.removeSource(s.id);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'test', child: Text('Probar ahora')),
                        PopupMenuItem(value: 'portal', child: Text('Abrir en portal')),
                        PopupMenuItem(value: 'delete', child: Text('Eliminar')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          const Divider(height: 28),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: const Text('Almacenamiento offline'),
            subtitle: Text(
              'Caché Wi-Fi: ${vStats.cacheAssets} recursos (${_fmtBytes(vStats.cacheBytes)} / ${_fmtBytes(vStats.cacheLimit)})\n'
              'Bóveda: ${vStats.vaultItems} items (${_fmtBytes(vStats.vaultBytes)})',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    final txt = host.exportBackup();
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
                    try {
                      final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
                      final path = res?.files.single.path;
                      if (path == null) return;
                      final rep = await host.importBackup(await File(path).readAsString());
                      m.showSnackBar(SnackBar(content: Text('Importado: +${rep.added} bóveda (${rep.skipped} omitidos)')));
                    } catch (err) {
                      m.showSnackBar(SnackBar(content: Text('Backup inválido: $err')));
                    }
                  },
                  child: const Text('Importar archivo'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    try {
                      final d = await Clipboard.getData('text/plain');
                      final rep = await host.importBackup(d?.text ?? '');
                      m.showSnackBar(SnackBar(content: Text('Importado: +${rep.added} bóveda (${rep.skipped} omitidos)')));
                    } catch (err) {
                      m.showSnackBar(SnackBar(content: Text('Backup inválido: $err')));
                    }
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
