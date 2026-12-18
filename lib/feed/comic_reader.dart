import 'dart:io';

import 'package:abyssal/engine.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Lector vertical continuo de páginas (cómics, mangas, galerías). Si el item aún no trae las
/// páginas, se las pide al motor (`resolveItem`) en lugar de abrir un navegador.
class ComicReaderScreen extends StatefulWidget {
  final AbyssalItem item;
  final AbyssalEngine engine;
  const ComicReaderScreen({super.key, required this.item, required this.engine});

  @override
  State<ComicReaderScreen> createState() => _ComicReaderScreenState();
}

class _ComicReaderScreenState extends State<ComicReaderScreen> {
  late Future<AbyssalItem> _future = _load();

  Future<AbyssalItem> _load() async {
    var it = widget.item;
    final needs = it.pages.isEmpty || (it.format == ContentFormat.comicChapter && it.pages.length < 3);
    if (needs) it = await widget.engine.resolveItem(it);
    if (it.pages.isEmpty && it.thumbnail != null) it = it.copyWith(pages: [it.thumbnail!]);
    return it;
  }

  String _origin(String url) {
    final u = Uri.tryParse(url);
    return (u == null || u.host.isEmpty) ? '' : '${u.scheme}://${u.host}/';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15)),
        actions: [
          IconButton(
            icon: const Icon(Icons.open_in_new),
            onPressed: () => launchUrl(Uri.parse(widget.item.canonicalUrl), mode: LaunchMode.externalApplication),
          ),
        ],
      ),
      body: FutureBuilder<AbyssalItem>(
        future: _future,
        builder: (ctx, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final it = snap.data;
          if (it == null || it.pages.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('No se encontraron páginas en este enlace.', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: () => setState(() => _future = _load()), child: const Text('Reintentar')),
                  ],
                ),
              ),
            );
          }
          final referer = _origin(it.canonicalUrl);
          return ListView.builder(
            cacheExtent: 1500,
            itemCount: it.pages.length + 1,
            itemBuilder: (_, i) {
              if (i == it.pages.length) {
                return const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('— fin —', style: TextStyle(color: Colors.white38))));
              }
              return _PageImage(ref: it.pages[i], index: i, total: it.pages.length, referer: referer);
            },
          );
        },
      ),
    );
  }
}

class _PageImage extends StatefulWidget {
  final MediaRef ref;
  final int index;
  final int total;
  final String referer;
  const _PageImage({required this.ref, required this.index, required this.total, required this.referer});

  @override
  State<_PageImage> createState() => _PageImageState();
}

class _PageImageState extends State<_PageImage> {
  int _retry = 0;

  @override
  Widget build(BuildContext context) {
    final r = widget.ref;
    final ratio = (r.aspect ?? 0.7).clamp(0.2, 3.0).toDouble();
    final box = AspectRatio(
      aspectRatio: ratio,
      child: ColoredBox(
        color: const Color(0xFF12141C),
        child: Center(child: Text('${widget.index + 1} / ${widget.total}', style: const TextStyle(color: Colors.white24))),
      ),
    );
    final lp = r.localPath;
    if (lp != null && File(lp).existsSync()) {
      return Image.file(File(lp), width: double.infinity, fit: BoxFit.fitWidth, errorBuilder: (_, __, ___) => box);
    }
    return Image.network(
      r.url,
      key: ValueKey('${r.url}#$_retry'),
      width: double.infinity,
      fit: BoxFit.fitWidth,
      headers: widget.referer.isEmpty ? null : {'Referer': widget.referer},
      loadingBuilder: (c, child, p) => p == null ? child : box,
      errorBuilder: (c, e, s) => AspectRatio(
        aspectRatio: ratio,
        child: ColoredBox(
          color: const Color(0xFF12141C),
          child: Center(
            child: TextButton.icon(
              onPressed: () => setState(() => _retry++),
              icon: const Icon(Icons.refresh),
              label: Text('Página ${widget.index + 1}: reintentar'),
            ),
          ),
        ),
      ),
    );
  }
}
