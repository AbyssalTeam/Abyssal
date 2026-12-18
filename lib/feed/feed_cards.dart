import 'dart:io';

import 'package:abyssal/bridge/engine_host.dart';
import 'package:abyssal/engine.dart';
import 'package:abyssal/feed/comic_reader.dart';
import 'package:abyssal/feed/inline_player.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

const _bg = Color(0xFF12141C);
const _ph = ColoredBox(color: Color(0xFF1A1D27), child: Center(child: Icon(Icons.image_outlined, color: Colors.white24, size: 40)));

String originOf(String url) {
  final u = Uri.tryParse(url);
  return (u == null || u.host.isEmpty) ? '' : '${u.scheme}://${u.host}/';
}

String timeAgo(DateTime? t) {
  if (t == null) return '';
  final d = DateTime.now().toUtc().difference(t.toUtc());
  if (d.inMinutes < 1) return 'ahora';
  if (d.inHours < 1) return 'hace ${d.inMinutes} min';
  if (d.inDays < 1) return 'hace ${d.inHours} h';
  if (d.inDays < 30) return 'hace ${d.inDays} d';
  return 'hace ${d.inDays ~/ 30} mes';
}

Future<void> openExternal(String url) async {
  try {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// Miniatura: archivo local si existe (caché/Bóveda), si no red con Referer del sitio.
class Thumb extends StatelessWidget {
  final MediaRef? media;
  final String referer;
  final BoxFit fit;
  const Thumb(this.media, {super.key, this.referer = '', this.fit = BoxFit.cover});

  @override
  Widget build(BuildContext context) {
    final r = media;
    if (r == null) return _ph;
    final lp = r.localPath;
    if (lp != null && File(lp).existsSync()) {
      return Image.file(File(lp), fit: fit, width: double.infinity, height: double.infinity, errorBuilder: (_, __, ___) => _ph);
    }
    return Image.network(
      r.url,
      fit: fit,
      width: double.infinity,
      height: double.infinity,
      headers: referer.isEmpty ? null : {'Referer': referer},
      errorBuilder: (_, __, ___) => _ph,
      loadingBuilder: (c, child, p) => p == null ? child : _ph,
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;
  final IconData? icon;
  final Color color;
  const _Badge(this.text, {this.icon, this.color = Colors.white});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: const Color(0xB0000000), borderRadius: BorderRadius.circular(8)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 12, color: color), const SizedBox(width: 3)],
          Text(text, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

String _offlineLabel(AbyssalItem it) {
  switch (it.offline) {
    case OfflineState.vaulted:
      return 'BÓVEDA';
    case OfflineState.wifiCached:
      return 'CACHÉ';
    case OfflineState.onlineOnly:
      return '';
  }
}

/// Estado del vídeo (no tenemos duración fiable en todas las fuentes): proveedor · directo · local.
String videoStatus(AbyssalItem it) {
  final parts = <String>[];
  final sec = it.extra['duration'];
  if (sec is num && sec > 0) {
    final m = sec ~/ 60, s = (sec % 60).toInt();
    parts.add('$m:${s.toString().padLeft(2, '0')}');
  }
  if (it.extra['live'] == true) parts.add('EN DIRECTO');
  final p = it.video?.provider;
  if (p != null && p != 'generic') parts.add(p.toUpperCase());
  final o = _offlineLabel(it);
  if (o.isNotEmpty) parts.add(o);
  return parts.isEmpty ? 'VÍDEO' : parts.join(' · ');
}

/// Tarjeta del feed. Cada formato tiene su tamaño; el contenedor pesado (WebView/vídeo) solo existe
/// cuando `playing` es true.
class ItemCard extends StatelessWidget {
  final AbyssalItem item;
  final EngineHost host;
  final bool playing;
  final VoidCallback onPlay;
  final VoidCallback onClose;
  const ItemCard({super.key, required this.item, required this.host, required this.playing, required this.onPlay, required this.onClose});

  @override
  Widget build(BuildContext context) {
    switch (item.format) {
      case ContentFormat.video16x9:
        return _VideoCard(item: item, host: host, vertical: false, playing: playing, onPlay: onPlay, onClose: onClose);
      case ContentFormat.video9x16:
        return _VideoCard(item: item, host: host, vertical: true, playing: playing, onPlay: onPlay, onClose: onClose);
      case ContentFormat.comicChapter:
      case ContentFormat.gallery:
        return _GalleryCard(item: item, host: host);
      case ContentFormat.textPost:
        return _TextCard(item: item, host: host);
    }
  }
}

class _Shell extends StatelessWidget {
  final AbyssalItem item;
  final EngineHost host;
  final Widget? media;
  final Widget? body;
  const _Shell({required this.item, required this.host, this.media, this.body});

  @override
  Widget build(BuildContext context) {
    final author = (item.author ?? '').isEmpty ? '' : ' · ${item.author}';
    final ago = timeAgo(item.publishedAt);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      color: _bg,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (media != null) media!,
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${item.sourceName}$author${ago.isEmpty ? '' : ' · $ago'}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Colors.white54)),
                const SizedBox(height: 3),
                Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.25)),
                if (body != null) ...[const SizedBox(height: 4), body!],
              ],
            ),
          ),
          _Actions(item: item, host: host),
        ],
      ),
    );
  }
}

class _VideoCard extends StatelessWidget {
  final AbyssalItem item;
  final EngineHost host;
  final bool vertical;
  final bool playing;
  final VoidCallback onPlay;
  final VoidCallback onClose;
  const _VideoCard({required this.item, required this.host, required this.vertical, required this.playing, required this.onPlay, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final referer = originOf(item.canonicalUrl);
    final poster = GestureDetector(
      onTap: onPlay,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Thumb(item.thumbnail, referer: referer),
          const Center(
            child: CircleAvatar(radius: 24, backgroundColor: Color(0x99000000), child: Icon(Icons.play_arrow_rounded, size: 34, color: Colors.white)),
          ),
          Positioned(right: 6, bottom: 6, child: _Badge(videoStatus(item))),
          Positioned(left: 6, top: 6, child: _Badge(vertical ? '9:16' : '16:9')),
        ],
      ),
    );
    final player = playing ? InlinePlayer(item: item, engine: host.engine, onClose: onClose) : poster;
    final ratio = vertical ? 9 / 16 : 16 / 9;
    final maxH = MediaQuery.of(context).size.height * 0.5; // deja ver parte de la siguiente tarjeta
    final media = vertical
        ? ColoredBox(
            color: Colors.black,
            child: Center(child: ConstrainedBox(constraints: BoxConstraints(maxHeight: maxH), child: AspectRatio(aspectRatio: ratio, child: player))),
          )
        : AspectRatio(aspectRatio: ratio, child: player);
    return _Shell(item: item, host: host, media: media);
  }
}

class _GalleryCard extends StatelessWidget {
  final AbyssalItem item;
  final EngineHost host;
  const _GalleryCard({required this.item, required this.host});

  @override
  Widget build(BuildContext context) {
    final real = item.thumbnail?.aspect ?? (item.pages.isNotEmpty ? item.pages.first.aspect : null);
    final ratio = (real ?? 4 / 5).clamp(0.6, 1.25).toDouble();
    final isComic = item.format == ContentFormat.comicChapter;
    final chapter = item.extra['chapter'];
    final label = isComic
        ? '${chapter is num ? 'CAP. ${chapter == chapter.toInt() ? chapter.toInt() : chapter}' : 'CAPÍTULO'}${item.pages.isNotEmpty ? ' · ${item.pages.length} PÁGS' : ''}'
        : (item.pages.length > 1 ? '${item.pages.length} IMÁGENES' : 'IMAGEN');
    final media = GestureDetector(
      onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ComicReaderScreen(item: item, engine: host.engine))),
      child: AspectRatio(
        aspectRatio: ratio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Thumb(item.thumbnail ?? (item.pages.isNotEmpty ? item.pages.first : null), referer: originOf(item.canonicalUrl)),
            Positioned(left: 6, top: 6, child: _Badge(label, icon: isComic ? Icons.menu_book_rounded : Icons.photo_library_outlined)),
            if (_offlineLabel(item).isNotEmpty) Positioned(right: 6, top: 6, child: _Badge(_offlineLabel(item), color: Colors.amber)),
            const Positioned(right: 6, bottom: 6, child: _Badge('LEER', icon: Icons.chrome_reader_mode_outlined)),
          ],
        ),
      ),
    );
    return _Shell(item: item, host: host, media: media);
  }
}

class _TextCard extends StatelessWidget {
  final AbyssalItem item;
  final EngineHost host;
  const _TextCard({required this.item, required this.host});

  @override
  Widget build(BuildContext context) {
    final body = (item.body ?? '').trim();
    final domain = Uri.tryParse(item.canonicalUrl)?.host ?? '';
    return _Shell(
      item: item,
      host: host,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (body.isNotEmpty) Text(body, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: Colors.white70, height: 1.3)),
          if (domain.isNotEmpty)
            InkWell(
              onTap: () => openExternal(item.canonicalUrl),
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(children: [
                  const Icon(Icons.link, size: 14, color: Colors.lightBlueAccent),
                  const SizedBox(width: 4),
                  Flexible(child: Text(domain, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.lightBlueAccent))),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

class _Actions extends StatefulWidget {
  final AbyssalItem item;
  final EngineHost host;
  const _Actions({required this.item, required this.host});

  @override
  State<_Actions> createState() => _ActionsState();
}

class _ActionsState extends State<_Actions> {
  bool _busy = false;

  Future<void> _vault() async {
    final it = widget.item;
    final e = widget.host.engine;
    final messenger = ScaffoldMessenger.of(context);
    if (it.offline == OfflineState.vaulted) {
      await e.unvault(it);
      return;
    }
    setState(() => _busy = true);
    final r = await e.vaultItem(it);
    if (!mounted) return;
    setState(() => _busy = false);
    messenger.showSnackBar(SnackBar(
      content: Text(r.status == VaultStatus.complete
          ? 'Guardado en la Bóveda'
          : (r.status == VaultStatus.partial ? 'Guardado parcial (faltan ${r.missing})' : 'No se pudo guardar')),
      duration: const Duration(seconds: 2),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final e = widget.host.engine;
    final liked = e.isLiked(it.id);
    final vaulted = it.offline == OfflineState.vaulted;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 8, 4),
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(liked ? Icons.favorite : Icons.favorite_border, size: 20, color: liked ? Colors.redAccent : Colors.white70),
            onPressed: () async {
              await e.like(it);
              if (mounted) setState(() {});
            },
          ),
          if (_busy)
            const Padding(padding: EdgeInsets.all(10), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
          else
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                vaulted ? Icons.bookmark : (it.offline == OfflineState.wifiCached ? Icons.cloud_done_outlined : Icons.bookmark_border),
                size: 20,
                color: vaulted ? Colors.amber : Colors.white70,
              ),
              onPressed: _vault,
            ),
          const Spacer(),
          TextButton.icon(
            onPressed: () => openExternal(it.canonicalUrl),
            icon: const Icon(Icons.open_in_new, size: 14),
            label: const Text('Abrir', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

class MarkerTile extends StatelessWidget {
  final MarkerEntry marker;
  const MarkerTile(this.marker, {super.key});

  @override
  Widget build(BuildContext context) {
    final diving = marker.kind == MarkerKind.diving;
    final color = diving ? Colors.lightBlueAccent : (marker.kind == MarkerKind.surfacing ? Colors.greenAccent : Colors.white38);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(children: [
        Expanded(child: Divider(color: color.withValues(alpha: 0.4))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(diving ? Icons.waves : Icons.wb_sunny_outlined, size: 16, color: color),
            const SizedBox(width: 6),
            Text(marker.label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
        Expanded(child: Divider(color: color.withValues(alpha: 0.4))),
      ]),
    );
  }
}
