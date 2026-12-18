import 'dart:async';
import 'dart:io';

import 'package:abyssal/engine.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// Reproductor BAJO DEMANDA: no existe hasta que el usuario toca la tarjeta y se libera al cerrarla
/// o al salir del scroll. Ejecuta el `PlaybackPlan` del motor (nativo / iframe / página).
class InlinePlayer extends StatefulWidget {
  final AbyssalItem item;
  final AbyssalEngine engine;
  final VoidCallback onClose;
  const InlinePlayer({super.key, required this.item, required this.engine, required this.onClose});

  @override
  State<InlinePlayer> createState() => _InlinePlayerState();
}

class _InlinePlayerState extends State<InlinePlayer> {
  VideoPlayerController? _vc;
  WebViewController? _wc;
  Timer? _timeout;
  String? _error;
  bool _loading = true;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _clearWeb() {
    final wc = _wc;
    _wc = null;
    if (wc != null) {
      unawaited(wc.loadRequest(Uri.parse('about:blank')).then<void>((_) {}, onError: (_) {}));
    }
  }

  @override
  void dispose() {
    _attempt++;
    _timeout?.cancel();
    _vc?.dispose();
    _vc = null;
    _clearWeb();
    super.dispose();
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _loading = false;
    });
  }

  Future<void> _start() async {
    final attempt = ++_attempt;
    _timeout?.cancel();
    final old = _vc;
    _vc = null;
    _clearWeb();
    await old?.dispose();
    if (!mounted || attempt != _attempt) return;
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      var it = widget.item;
      if (it.video == null) it = await widget.engine.resolveItem(it);
      if (!mounted || attempt != _attempt) return;
      final plan = widget.engine.playbackFor(it);
      if (!plan.isPlayable) {
        _fail('Este contenido no ofrece un reproductor que se pueda incrustar.');
        return;
      }
      if (plan.mode == PlaybackMode.direct || plan.mode == PlaybackMode.hls) {
        await _startNative(plan, attempt);
      } else {
        _startWeb(plan);
      }
    } catch (e) {
      _fail('No se pudo preparar la reproducción: $e');
    }
  }

  Future<void> _startNative(PlaybackPlan plan, int attempt) async {
    final local = !plan.url.startsWith('http');
    final c = local
        ? VideoPlayerController.file(File(plan.url))
        : VideoPlayerController.networkUrl(Uri.parse(plan.url), httpHeaders: plan.headers);
    _vc = c;
    try {
      await c.initialize().timeout(const Duration(seconds: 15));
      if (!mounted || attempt != _attempt) {
        if (_vc == c) _vc = null;
        await c.dispose();
        return;
      }
      await c.setLooping(true);
      await c.play();
      setState(() => _loading = false);
    } on TimeoutException {
      if (_vc == c) _vc = null;
      await c.dispose();
      _fail('El vídeo tardó demasiado en cargar (timeout 15s).');
    } catch (e) {
      if (_vc == c) _vc = null;
      await c.dispose();
      _fail('El origen no permite reproducir este vídeo ($e)');
    }
  }

  void _startWeb(PlaybackPlan plan) {
    final wc = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) {
          _timeout?.cancel();
          if (mounted) setState(() => _loading = false);
        },
        onWebResourceError: (err) {
          if (err.isForMainFrame == true) {
            _timeout?.cancel();
            _fail('Error al cargar el reproductor (${err.errorCode}): ${err.description}');
          }
        },
      ));
    final p = wc.platform;
    if (p is AndroidWebViewController) {
      p.setMediaPlaybackRequiresUserGesture(false);
    }
    if (plan.mode == PlaybackMode.embedHtml && plan.html != null) {
      wc.loadHtmlString(plan.html!, baseUrl: plan.baseUrl);
    } else {
      wc.loadRequest(Uri.parse(plan.url));
    }
    _wc = wc;
    // si el origen nunca termina de cargar (embed bloqueado), se ofrece el fallback
    _timeout = Timer(const Duration(seconds: 15), () {
      if (mounted && _loading) _fail('El origen tarda demasiado o bloquea la reproducción incrustada.');
    });
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final vc = _vc;
    final wc = _wc;
    Widget content = const ColoredBox(color: Colors.black);
    if (_error == null) {
      if (vc != null && vc.value.isInitialized) {
        content = GestureDetector(
          onTap: () => setState(() => vc.value.isPlaying ? vc.pause() : vc.play()),
          child: ColoredBox(
            color: Colors.black,
            child: Center(child: AspectRatio(aspectRatio: vc.value.aspectRatio, child: VideoPlayer(vc))),
          ),
        );
      } else if (wc != null) {
        content = WebViewWidget(controller: wc);
      }
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (_loading && _error == null) const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        if (_error != null)
          ColoredBox(
            color: const Color(0xEE000000),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.error_outline, color: Colors.white54),
                  const SizedBox(height: 6),
                  Text(_error!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: Colors.white70)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(onPressed: _start, icon: const Icon(Icons.refresh, size: 16), label: const Text('Reintentar')),
                      OutlinedButton.icon(
                        onPressed: () => launchUrl(Uri.parse(widget.item.canonicalUrl), mode: LaunchMode.externalApplication),
                        icon: const Icon(Icons.open_in_new, size: 16),
                        label: const Text('Abrir origen'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        Positioned(
          top: 4,
          right: 4,
          child: IconButton(
            style: IconButton.styleFrom(backgroundColor: const Color(0x99000000), visualDensity: VisualDensity.compact),
            icon: const Icon(Icons.close, size: 18, color: Colors.white),
            onPressed: widget.onClose,
          ),
        ),
      ],
    );
  }
}
