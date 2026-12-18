import 'dart:convert';

import 'package:abyssal/engine/adapters/extractor_spec.dart';
import 'package:abyssal/engine/adapters/feed_parsing.dart';
import 'package:abyssal/engine/adapters/source_adapter.dart';
import 'package:abyssal/engine/core/text_utils.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:abyssal/engine/resolver/media_resolver.dart';
import 'package:html/parser.dart' as html_parser;

/// Extractor dinámico CONTROLADO: ejecuta recetas declarativas (`ExtractorSpec`) añadidas en tiempo
/// de ejecución. Sin código arbitrario: selectores/rutas + límites de items, bytes y hosts.
class DynamicExtractorAdapter extends SourceAdapter {
  final Map<String, ExtractorSpec> _specs = {};
  DynamicExtractorAdapter([Iterable<ExtractorSpec> specs = const []]) {
    for (final s in specs) {
      if (s.validate().isEmpty) _specs[s.id] = s;
    }
  }

  @override
  String get id => 'dynamic';
  @override
  String get displayName => 'Extractor dinámico (recetas)';

  List<ExtractorSpec> get specs => List.unmodifiable(_specs.values);

  /// Añade/reemplaza una receta. Devuelve los errores de validación (vacío = aceptada).
  List<String> addSpec(ExtractorSpec spec) {
    final errs = spec.validate();
    if (errs.isEmpty) _specs[spec.id] = spec;
    return errs;
  }

  bool removeSpec(String specId) => _specs.remove(specId) != null;

  @override
  double match(Uri url) => _specs.values.any((s) => s.matches(url)) ? 0.97 : 0;

  @override
  Future<SourceDescriptor?> configure(Uri url, String sourceId, AdapterContext ctx) async {
    final spec = _specs.values.where((s) => s.matches(url)).firstOrNull;
    if (spec == null) return null;
    if (!spec.hostAllowed(url.host)) {
      ctx.note('host ${url.host} fuera de allowHosts de "${spec.id}"');
      return null;
    }
    return SourceDescriptor(id: sourceId, adapterId: id, url: url.toString(), endpoint: url.toString(), name: spec.name, params: {'specId': spec.id});
  }

  @override
  Future<AdapterResult> fetch(SourceDescriptor source, AdapterContext ctx) async {
    final spec = _specs[source.params['specId']];
    if (spec == null) {
      ctx.note('receta "${source.params['specId']}" no registrada');
      return AdapterResult.empty;
    }
    final url = Uri.parse(source.endpoint);
    if (!spec.hostAllowed(url.host)) {
      ctx.note('bloqueado: ${url.host} no está en allowHosts');
      return AdapterResult.empty;
    }
    final r = await ctx.get(url, tag: 'DYN', headers: spec.headers, maxBytes: spec.maxBytes);
    if (r == null || !r.ok) return AdapterResult.empty;
    final now = ctx.clock.now();
    final out = <AbyssalItem>[];
    var blocked = 0;

    AbyssalItem? build(Map<String, List<String>> f) {
      final title = collapseWs(f['title']?.firstOrNull ?? '');
      final link = absoluteUrl(r.url, f['url']?.firstOrNull ?? '');
      if (title.isEmpty || link.isEmpty) return null;
      final host = Uri.tryParse(link)?.host ?? '';
      if (!spec.hostAllowed(host)) {
        blocked++;
        return null;
      }
      bool okHost(String u) => spec.hostAllowed(Uri.tryParse(u)?.host ?? '');
      final thumb = MediaResolver.cleanThumbnail(absoluteUrl(r.url, f['image']?.firstOrNull ?? ''));
      final pages = <MediaRef>[
        for (final p in f['pages'] ?? const <String>[])
          if (okHost(absoluteUrl(r.url, p))) MediaRef(url: absoluteUrl(r.url, p)),
      ];
      final vurl = absoluteUrl(r.url, f['video']?.firstOrNull ?? '');
      MediaRef? video;
      if (vurl.isNotEmpty && isVideoUrl(vurl) && okHost(vurl)) {
        video = MediaRef(url: vurl, kind: isHlsUrl(vurl) ? MediaKind.hls : MediaKind.video);
      }
      ContentFormat fmt;
      if (spec.format != 'auto') {
        fmt = ContentFormat.values.firstWhere((x) => x.name == spec.format);
      } else if (video != null) {
        fmt = ContentFormat.video16x9;
      } else if (pages.length >= 2) {
        fmt = ContentFormat.gallery;
      } else if (thumb != null) {
        fmt = ContentFormat.gallery;
      } else {
        fmt = ContentFormat.textPost;
      }
      final body = f['body']?.firstOrNull;
      return AbyssalItem.create(
        sourceId: source.id, adapterId: id, sourceName: source.name, title: title, canonicalUrl: link, format: fmt, fetchedAt: now,
        author: f['author']?.firstOrNull, body: body == null ? null : clip(htmlToText(body), 600), thumbnail: thumb, video: video,
        pages: pages.isEmpty && thumb != null && fmt == ContentFormat.gallery ? [thumb] : pages,
        publishedAt: FeedParsing.parseDate(f['date']?.firstOrNull),
        extra: {'spec': spec.id},
      );
    }

    final limit = spec.maxItems.clamp(1, ExtractorSpec.hardMaxItems);
    if (spec.mode == 'json') {
      final dynamic j;
      try {
        j = jsonDecode(r.text);
      } catch (e) {
        ctx.parseError('JSON inválido: $e');
        return AdapterResult.empty;
      }
      var nodes = ExtractorSpec.evalJson(j, spec.items);
      if (nodes.length == 1 && nodes.first is List) nodes = nodes.first as List<dynamic>;
      for (final it in nodes.take(limit)) {
        final f = <String, List<String>>{
          for (final e in spec.fields.entries) e.key: ExtractorSpec.evalJson(it, e.value).map((v) => v.toString()).toList(),
        };
        final built = build(f);
        if (built != null) out.add(built);
      }
    } else {
      final doc = html_parser.parse(r.text);
      for (final el in doc.querySelectorAll(spec.items).take(limit)) {
        final f = <String, List<String>>{for (final e in spec.fields.entries) e.key: ExtractorSpec.evalHtml(el, e.value)};
        final built = build(f);
        if (built != null) out.add(built);
      }
    }
    if (blocked > 0) ctx.note('$blocked items descartados por allowHosts');
    return AdapterResult(out, title: spec.name);
  }
}
