import 'dart:async';

import 'package:abyssal/bridge/engine_host.dart';
import 'package:abyssal/engine.dart';
import 'package:abyssal/feed/feed_cards.dart';
import 'package:flutter/material.dart';

/// Pantalla principal de PRUEBAS: scroll vertical continuo de tarjetas mezcladas (sin categorías,
/// sin PageView) + panel de depuración arriba. Todo el contenido viene del Engine.
class FeedScreen extends StatefulWidget {
  final EngineHost host;
  final bool active;
  const FeedScreen({super.key, required this.host, this.active = true});

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  String? _activeKey; // única tarjeta con reproductor montado

  @override
  void didUpdateWidget(FeedScreen old) {
    super.didUpdateWidget(old);
    if (!widget.active && old.active && _activeKey != null) {
      _activeKey = null;
    }
  }

  void _play(String key) => setState(() => _activeKey = key);

  void _close(String key) {
    if (_activeKey == key && mounted) setState(() => _activeKey = null);
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          DebugPanel(host: host),
          Expanded(
            child: ListenableBuilder(
              listenable: host,
              builder: (ctx, _) {
                final entries = host.entries;
                if (entries.isEmpty) {
                  return const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Sin contenido todavía. Pulsa recargar o añade un enlace (+).', textAlign: TextAlign.center)));
                }
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 24),
                  cacheExtent: 500,
                  itemCount: entries.length,
                  itemBuilder: (ctx, i) {
                    final e = entries[i];
                    return switch (e) {
                      MarkerEntry() => KeyedSubtree(key: ValueKey(e.key), child: MarkerTile(e)),
                      ItemEntry() => _Slot(
                          key: ValueKey(e.key),
                          index: i,
                          host: host,
                          item: e.item,
                          playing: _activeKey == e.key,
                          onPlay: () => _play(e.key),
                          onClose: () => _close(e.key),
                        ),
                    };
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Avisa al motor de que la tarjeta entró en pantalla (profundidad, lookahead, resolución de enlaces)
/// y suelta el reproductor si la tarjeta sale del scroll.
class _Slot extends StatefulWidget {
  final int index;
  final EngineHost host;
  final AbyssalItem item;
  final bool playing;
  final VoidCallback onPlay;
  final VoidCallback onClose;
  const _Slot({super.key, required this.index, required this.host, required this.item, required this.playing, required this.onPlay, required this.onClose});

  @override
  State<_Slot> createState() => _SlotState();
}

class _SlotState extends State<_Slot> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.host.engine.onVisible(widget.index);
    });
  }

  @override
  void dispose() {
    if (widget.playing) {
      final close = widget.onClose;
      WidgetsBinding.instance.addPostFrameCallback((_) => close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ItemCard(item: widget.item, host: widget.host, playing: widget.playing, onPlay: widget.onPlay, onClose: widget.onClose);
}

// ───────────────────────────── panel de depuración ─────────────────────────────
class DebugPanel extends StatefulWidget {
  final EngineHost host;
  const DebugPanel({super.key, required this.host});

  @override
  State<DebugPanel> createState() => _DebugPanelState();
}

class _DebugPanelState extends State<DebugPanel> {
  bool _reloading = false;
  bool _expanded = true;

  Future<void> _reload() async {
    final messenger = ScaffoldMessenger.of(context);
    if (!widget.host.snapshot.network.isOnline) {
      messenger.showSnackBar(SnackBar(
        content: Text(widget.host.forcedOffline
            ? 'Modo OFFLINE forzado: desactívalo para recargar.'
            : 'Sin red disponible para recargar fuentes.'),
        duration: const Duration(seconds: 2),
      ));
      return;
    }
    setState(() => _reloading = true);
    try {
      await widget.host.reload();
    } finally {
      if (mounted) setState(() => _reloading = false);
    }
  }

  void _mix() {
    final added = widget.host.mix();
    if (added == 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Pozo vacío: no hay más ítems para mezclar.'),
        duration: Duration(seconds: 2),
      ));
    }
  }

  Future<void> _addLink() async {
    final ctrl = TextEditingController();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Añadir enlace'),
          content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(hintText: 'YouTube, blog, r/sub, web de cómics…')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Detectar')),
          ],
        ),
      );
      if (go != true || ctrl.text.trim().isEmpty) return;
      messenger.showSnackBar(const SnackBar(content: Text('Detectando…'), duration: Duration(seconds: 30)));
      final r = await widget.host.addLink(ctrl.text);
      messenger.hideCurrentSnackBar();
      final msg = r.found
          ? 'Añadido: ${r.descriptor!.name} (${r.descriptor!.adapterId}, ${r.result!.items.length} items)'
          : 'No se detectó contenido: ${r.attempts.map((a) => a.toString()).join(' | ')}';
      messenger.showSnackBar(SnackBar(content: Text(msg.length > 220 ? '${msg.substring(0, 220)}…' : msg), duration: const Duration(seconds: 6)));
    } finally {
      ctrl.dispose();
    }
  }

  Color _lvColor(LogLevel l) {
    switch (l) {
      case LogLevel.debug:
        return Colors.grey;
      case LogLevel.info:
        return Colors.greenAccent;
      case LogLevel.warn:
        return Colors.amber;
      case LogLevel.error:
        return Colors.redAccent;
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    return ListenableBuilder(
      listenable: Listenable.merge([host, host.logger]),
      builder: (ctx, _) {
        final entries = host.entries;
        final items = entries.whereType<ItemEntry>().map((e) => e.item).toList();
        final markers = entries.length - items.length;
        final byAdapter = <String, int>{};
        final byFormat = <ContentFormat, int>{};
        for (final i in items) {
          byAdapter[i.adapterId] = (byAdapter[i.adapterId] ?? 0) + 1;
          byFormat[i.format] = (byFormat[i.format] ?? 0) + 1;
        }
        final net = host.snapshot.network;
        final stats = host.engine.tracker.connectorStats.values.toList();
        final errors = stats.where((s) => s.activeError != null).toList();
        final loading = _reloading || host.isRefreshing;
        final logLines = host.logger.lines.where((l) => l.level != LogLevel.debug).toList();
        final last = logLines.length > 3 ? logLines.sublist(logLines.length - 3) : logLines;
        const small = TextStyle(fontSize: 10.5, color: Colors.white70, height: 1.25);
        return Container(
          width: double.infinity,
          color: const Color(0xFF0E1017),
          padding: const EdgeInsets.fromLTRB(10, 4, 6, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  GestureDetector(
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Text('DEBUG ${_expanded ? '▾' : '▸'}  ${items.length} items${markers > 0 ? ' +$markers marc.' : ''} · pozo ${host.snapshot.poolSize}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.lightBlueAccent)),
                  ),
                  const Spacer(),
                  if (loading)
                    const Padding(padding: EdgeInsets.all(10), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)))
                  else
                    IconButton(visualDensity: VisualDensity.compact, tooltip: 'Recargar fuentes', icon: const Icon(Icons.refresh, size: 20), onPressed: _reload),
                  IconButton(visualDensity: VisualDensity.compact, tooltip: 'Mezclar más', icon: const Icon(Icons.shuffle, size: 20), onPressed: _mix),
                  IconButton(visualDensity: VisualDensity.compact, tooltip: 'Añadir enlace', icon: const Icon(Icons.add_link, size: 20), onPressed: _addLink),
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(host.forcedOffline ? 'OFFLINE' : (net.isOnline ? 'ONLINE' : 'SIN RED'), style: const TextStyle(fontSize: 11)),
                    avatar: Icon(host.forcedOffline || !net.isOnline ? Icons.cloud_off : Icons.cloud_done, size: 14),
                    selected: host.forcedOffline,
                    onSelected: host.setForcedOffline,
                  ),
                ],
              ),
              if (_expanded) ...[
                Text('red: ${net.name}${host.forcedOffline ? ' (forzada)' : ''} · adaptadores: ${byAdapter.isEmpty ? '—' : byAdapter.entries.map((e) => '${e.key} ${e.value}').join(' · ')}', style: small),
                Text('formatos: ${byFormat.isEmpty ? '—' : byFormat.entries.map((e) => '${e.key.name} ${e.value}').join(' · ')}', style: small),
                if (stats.isNotEmpty)
                  Text('consultas: ${stats.map((s) => '${s.connectorId} ${s.successes}/${s.fetches} ok').join(' · ')}', style: small),
                for (final s in errors) Text('⚠ ${s.connectorId}: ${s.activeError}', maxLines: 1, overflow: TextOverflow.ellipsis, style: small.copyWith(color: Colors.amber)),
                for (final l in last)
                  Text(l.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, fontFamily: 'monospace', color: _lvColor(l.level))),
              ],
            ],
          ),
        );
      },
    );
  }
}
