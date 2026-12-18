import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:html/dom.dart' as dom;

/// Receta DECLARATIVA para extraer contenido de un sitio concreto. No ejecuta código:
/// solo selectores CSS (modo html) o rutas tipo `a.b[*].c` (modo json), con límites duros.
///
/// Expresión HTML:  `selector@atributo` · atributos especiales: `text`, `html` · alternativas con ` || `.
///   Ej.: `h2 a@href`, `img@data-src || img@src`, `@href` (el propio elemento del item).
/// Expresión JSON:  `data.items[*].url`, `media[0].src`, alternativas con ` || `.
class ExtractorSpec {
  final String id;
  final String name;

  /// RegExp (texto) contra la URL completa para que esta receta se aplique.
  final String match;
  final String mode; // 'html' | 'json'

  /// html: selector CSS de cada item · json: ruta a la lista de items.
  final String items;
  final Map<String, String> fields;

  /// 'auto' o un `ContentFormat.name`.
  final String format;

  /// Hosts permitidos: solo se consulta y solo se aceptan URLs de estos hosts (y subdominios).
  final List<String> allowHosts;
  final Map<String, String> headers;
  final int maxItems;
  final int maxBytes;

  static const hardMaxItems = 200;
  static const hardMaxBytes = 5 * 1024 * 1024;
  static const knownFields = {'title', 'url', 'image', 'video', 'author', 'date', 'body', 'pages'};

  const ExtractorSpec({
    required this.id,
    required this.name,
    required this.match,
    required this.mode,
    required this.items,
    required this.fields,
    required this.allowHosts,
    this.format = 'auto',
    this.headers = const {},
    this.maxItems = 60,
    this.maxBytes = 2 * 1024 * 1024,
  });

  factory ExtractorSpec.fromJson(Map<String, dynamic> j) => ExtractorSpec(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? j['id'] ?? '').toString(),
        match: (j['match'] ?? '').toString(),
        mode: (j['mode'] ?? 'html').toString(),
        items: (j['items'] ?? '').toString(),
        fields: Map<String, String>.from(((j['fields'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString()))),
        allowHosts: ((j['allowHosts'] as List?) ?? const []).map((e) => e.toString().toLowerCase()).toList(),
        format: (j['format'] ?? 'auto').toString(),
        headers: Map<String, String>.from(((j['headers'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString()))),
        maxItems: (j['maxItems'] as num?)?.toInt() ?? 60,
        maxBytes: (j['maxBytes'] as num?)?.toInt() ?? 2 * 1024 * 1024,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'match': match,
        'mode': mode,
        'items': items,
        'fields': fields,
        'format': format,
        'allowHosts': allowHosts,
        if (headers.isNotEmpty) 'headers': headers,
        'maxItems': maxItems,
        'maxBytes': maxBytes,
      };

  /// Devuelve la lista de problemas (vacía = receta válida).
  List<String> validate() {
    final e = <String>[];
    if (!RegExp(r'^[a-z0-9_-]{2,40}$').hasMatch(id)) e.add('id inválido (a-z, 0-9, _ y -; 2-40 caracteres)');
    if (mode != 'html' && mode != 'json') e.add('mode debe ser "html" o "json"');
    if (items.trim().isEmpty) e.add('falta "items"');
    if (match.length > 200) e.add('match demasiado largo');
    try {
      RegExp(match);
    } catch (_) {
      e.add('match no es una RegExp válida');
    }
    if (!fields.containsKey('title')) e.add('falta el campo "title"');
    if (!fields.containsKey('url')) e.add('falta el campo "url"');
    for (final k in fields.keys) {
      if (!knownFields.contains(k)) e.add('campo desconocido "$k"');
      if (fields[k]!.length > 200) e.add('expresión de "$k" demasiado larga');
    }
    if (allowHosts.isEmpty) e.add('allowHosts no puede estar vacío');
    if (allowHosts.any((h) => h.contains('/') || h.contains('*') || h.isEmpty)) e.add('allowHosts: solo nombres de host');
    if (format != 'auto' && !ContentFormat.values.any((f) => f.name == format)) e.add('format desconocido');
    if (maxItems < 1 || maxItems > hardMaxItems) e.add('maxItems fuera de 1..$hardMaxItems');
    if (maxBytes < 1024 || maxBytes > hardMaxBytes) e.add('maxBytes fuera de 1KB..5MB');
    if (headers.keys.any((k) => k.toLowerCase() == 'cookie' || k.toLowerCase() == 'authorization') && headers.length > 4) {
      e.add('demasiadas cabeceras');
    }
    return e;
  }

  bool matches(Uri url) {
    try {
      return RegExp(match).hasMatch(url.toString());
    } catch (_) {
      return false;
    }
  }

  bool hostAllowed(String host) {
    final h = host.toLowerCase();
    return allowHosts.any((a) => h == a || h.endsWith('.$a'));
  }

  // ───────── evaluación HTML ─────────
  static List<String> evalHtml(dom.Element item, String expr) {
    for (final alt in expr.split('||')) {
      final part = alt.trim();
      if (part.isEmpty) continue;
      final at = part.lastIndexOf('@');
      final sel = at >= 0 ? part.substring(0, at).trim() : part;
      final attr = at >= 0 ? part.substring(at + 1).trim() : 'text';
      final els = sel.isEmpty ? [item] : item.querySelectorAll(sel);
      final vals = <String>[];
      for (final el in els) {
        final v = switch (attr) {
          'text' => collapseWs(el.text),
          'html' => el.innerHtml,
          _ => (el.attributes[attr] ?? '').trim(),
        };
        if (v.isNotEmpty) vals.add(v);
      }
      if (vals.isNotEmpty) return vals;
    }
    return const [];
  }

  // ───────── evaluación JSON ─────────
  static List<dynamic> evalJson(dynamic root, String expr) {
    for (final alt in expr.split('||')) {
      final path = alt.trim();
      if (path.isEmpty) continue;
      var cur = <dynamic>[root];
      final tokens = RegExp(r'([A-Za-z0-9_\-]+)|\[(\*|\d+)\]').allMatches(path);
      for (final t in tokens) {
        final next = <dynamic>[];
        final key = t.group(1);
        final idx = t.group(2);
        for (final c in cur) {
          if (key != null) {
            if (c is Map && c.containsKey(key)) next.add(c[key]);
          } else if (idx == '*') {
            if (c is List) next.addAll(c);
          } else if (idx != null) {
            final i = int.parse(idx);
            if (c is List && i < c.length) next.add(c[i]);
          }
        }
        cur = next;
        if (cur.isEmpty) break;
      }
      final vals = cur.where((v) => v != null && (v is! String || v.trim().isNotEmpty)).toList();
      if (vals.isNotEmpty) return vals;
    }
    return const [];
  }
}
