// Prueba el motor SIN móvil ni emulador, contra la red real:
//   dart --packages=.dart_tool/package_config.json tool/engine_demo.dart <url> [--resolve] [-v]
// (o: make demo URL=https://...)
import 'dart:io';

import 'package:abyssal/engine.dart';

Future<void> main(List<String> args) async {
  final flags = args.where((a) => a.startsWith('-')).toSet();
  final urls = args.where((a) => !a.startsWith('-')).toList();
  if (urls.isEmpty) {
    stderr.writeln('uso: engine_demo.dart <url> [--resolve] [-v]');
    exit(64);
  }
  final gw = DartIoHttpGateway();
  final tracker = SessionTracker();
  final log = MemoryLogger(echo: flags.contains('-v') ? stdout.writeln : null);
  final reg = AdapterRegistry(http: gw, sink: tracker, log: log);
  for (final a in <SourceAdapter>[const JsonListingAdapter(), const AtomYoutubeAdapter(), const RssAdapter(), const HtmlComicsAdapter()]) {
    reg.register(a);
  }

  final det = await reg.detect(urls.first);
  stdout.writeln('— Detección —');
  for (final a in det.attempts) {
    stdout.writeln('  $a');
  }
  if (!det.found) {
    stdout.writeln('✗ No se encontró contenido. Repite con -v para ver las peticiones.');
    gw.close();
    exit(1);
  }
  final items = det.result!.items;
  final counts = <ContentFormat, int>{};
  for (final i in items) {
    counts[i.format] = (counts[i.format] ?? 0) + 1;
  }
  stdout.writeln('\n✓ ${det.descriptor!.name} · conector ${det.descriptor!.adapterId} · ${items.length} items');
  stdout.writeln('  ${counts.entries.map((e) => '${e.value} ${e.key.name}').join(' · ')}');
  final resolver = MediaResolver(http: gw, log: log);
  var n = 0;
  for (var item in items.take(10)) {
    if (flags.contains('--resolve')) item = await resolver.enrich(item);
    final plan = resolver.planFor(item);
    stdout.writeln('\n${(++n).toString().padLeft(2)}. [${item.format.name} ${item.aspectRatio.toStringAsFixed(2)}] ${item.title}');
    stdout.writeln('    ${item.canonicalUrl}');
    if (item.thumbnail != null) stdout.writeln('    miniatura: ${item.thumbnail!.url}');
    if (item.pages.isNotEmpty) stdout.writeln('    páginas: ${item.pages.length} (primera: ${item.pages.first.url})');
    if (plan.isPlayable) stdout.writeln('    reproducción: ${plan.mode.name} · ${plan.reason}');
  }
  stdout.writeln('\n${tracker.diagnosticsText()}');
  gw.close();
}
