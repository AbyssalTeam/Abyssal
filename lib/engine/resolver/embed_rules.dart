import 'package:abyssal/engine/core/text_utils.dart';

class EmbedMatch {
  final String provider;
  final String id;

  /// URL del iframe oficial (para TikTok/YouTube la construye PlaybackPlan).
  final String embedUrl;

  /// Vertical corto (Shorts, TikTok…).
  final bool vertical;
  const EmbedMatch(this.provider, this.id, this.embedUrl, {this.vertical = false});
}

/// Convierte enlaces de páginas de vídeo en el REPRODUCTOR EMBEBIBLE OFICIAL del sitio.
/// Solo mira la URL (sin red). Para añadir un sitio: una regla más aquí.
class EmbedRules {
  static EmbedMatch? forUrl(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return null;
    final h = u.host.toLowerCase().replaceFirst(RegExp(r'^(www\.|m\.)'), '');
    final p = u.path;

    final yid = youtubeId(url);
    if (isYoutubeHost(url) && yid != null) {
      return EmbedMatch('youtube', yid, 'https://www.youtube.com/embed/$yid', vertical: p.contains('/shorts/'));
    }
    if (h.endsWith('tiktok.com')) {
      final m = RegExp(r'/video/(\d+)').firstMatch(p);
      if (m != null) {
        return EmbedMatch('tiktok', m.group(1)!, 'https://www.tiktok.com/player/v1/${m.group(1)}', vertical: true);
      }
    }
    if (h == 'vimeo.com') {
      final m = RegExp(r'^/(?:channels/[^/]+/|groups/[^/]+/videos/)?(\d{6,})').firstMatch(p);
      if (m != null) return EmbedMatch('vimeo', m.group(1)!, 'https://player.vimeo.com/video/${m.group(1)}?autoplay=1');
    }
    if (h.endsWith('dailymotion.com')) {
      final m = RegExp(r'/video/([a-zA-Z0-9]+)').firstMatch(p);
      if (m != null) return EmbedMatch('dailymotion', m.group(1)!, 'https://www.dailymotion.com/embed/video/${m.group(1)}?autoplay=1');
    }
    if (h == 'streamable.com') {
      final m = RegExp(r'^/(?!e/)([a-z0-9]{4,10})$').firstMatch(p);
      if (m != null) return EmbedMatch('streamable', m.group(1)!, 'https://streamable.com/e/${m.group(1)}?autoplay=1');
    }
    if (h.endsWith('pornhub.com')) {
      final k = u.queryParameters['viewkey'];
      if (k != null && k.isNotEmpty && p.contains('view_video')) {
        return EmbedMatch('pornhub', k, 'https://www.pornhub.com/embed/$k');
      }
      final m = RegExp(r'^/embed/([a-z0-9]+)').firstMatch(p);
      if (m != null) return EmbedMatch('pornhub', m.group(1)!, 'https://www.pornhub.com/embed/${m.group(1)}');
    }
    return null;
  }

  /// Busca iframes de reproductores conocidos dentro de un HTML.
  static EmbedMatch? fromHtml(String body) {
    final all = RegExp(r'''<iframe[^>]+src=["']([^"']+)["']''', caseSensitive: false).allMatches(body);
    for (final x in all.take(12)) {
      var s = (x.group(1) ?? '').trim();
      if (s.startsWith('//')) s = 'https:$s';
      final y = RegExp(r'youtube(?:-nocookie)?\.com/embed/([A-Za-z0-9_-]{11})').firstMatch(s);
      if (y != null) return EmbedMatch('youtube', y.group(1)!, 'https://www.youtube.com/embed/${y.group(1)}');
      final v = RegExp(r'^https://player\.vimeo\.com/video/(\d+)').firstMatch(s);
      if (v != null) return EmbedMatch('vimeo', v.group(1)!, s);
      final d = RegExp(r'^https://www\.dailymotion\.com/embed/video/([a-zA-Z0-9]+)').firstMatch(s);
      if (d != null) return EmbedMatch('dailymotion', d.group(1)!, s);
      final st = RegExp(r'^https://streamable\.com/e/([a-z0-9]+)').firstMatch(s);
      if (st != null) return EmbedMatch('streamable', st.group(1)!, s);
      final ph = RegExp(r'^https://www\.pornhub\.com/embed/([a-z0-9]+)').firstMatch(s);
      if (ph != null) return EmbedMatch('pornhub', ph.group(1)!, s);
    }
    return null;
  }
}
