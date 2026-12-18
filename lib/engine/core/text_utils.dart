import 'package:html/parser.dart' as html_parser;

String collapseWs(String t) => t.replaceAll(RegExp(r'\s+'), ' ').trim();

String decodeEntities(String s) {
  if (!s.contains('&')) return s;
  try {
    return html_parser.parseFragment(s).text ?? s;
  } catch (_) {
    return s;
  }
}

/// HTML → texto plano (respeta saltos de párrafo).
String htmlToText(String h) {
  final t = h.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n').replaceAll(RegExp(r'</p>', caseSensitive: false), '\n');
  try {
    return (html_parser.parseFragment(t).text ?? '').trim();
  } catch (_) {
    return t;
  }
}

String absoluteUrl(Uri base, String ref) {
  final t = ref.trim();
  if (t.isEmpty) return '';
  try {
    return base.resolve(t).toString();
  } catch (_) {
    return '';
  }
}

String clip(Object? o, [int n = 300]) {
  final s = '$o';
  return s.length > n ? '${s.substring(0, n)}…' : s;
}

final _imgExt = RegExp(r'\.(jpe?g|png|gif|webp|avif|bmp)(\?|#|$)', caseSensitive: false);
final _vidExt = RegExp(r'\.(mp4|webm|mov|m4v)(\?|#|$)', caseSensitive: false);
final _hlsExt = RegExp(r'\.m3u8(\?|#|$)', caseSensitive: false);

bool isImageUrl(String u) => _imgExt.hasMatch(u);
bool isDirectVideoUrl(String u) => _vidExt.hasMatch(u);
bool isHlsUrl(String u) => _hlsExt.hasMatch(u);
bool isVideoUrl(String u) => isDirectVideoUrl(u) || isHlsUrl(u);

String? youtubeId(String u) {
  final m = RegExp(r'(?:[?&]v=|youtu\.be/|/shorts/|/embed/|/live/)([A-Za-z0-9_-]{11})').firstMatch(u);
  return m?.group(1);
}

bool isYoutubeHost(String u) {
  final h = (Uri.tryParse(u)?.host ?? '').toLowerCase();
  return h.endsWith('youtube.com') || h == 'youtu.be' || h.endsWith('youtube-nocookie.com');
}
