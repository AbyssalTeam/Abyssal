import 'dart:async';
import 'dart:io';

import 'package:abyssal/engine.dart';
import 'package:flutter_test/flutter_test.dart';

late HttpServer server;
late String base;
late Directory tmp;
late DartIoHttpGateway gw;

const feed = '<?xml version="1.0"?><rss version="2.0"><channel><title>Local</title>'
    '<item><title>Uno</title><link>http://example.test/1</link><description>Texto</description></item>'
    '<item><title>Dos</title><link>http://example.test/2</link><description>Texto</description></item></channel></rss>';

void main() {
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('abyssal_gw_');
    gw = DartIoHttpGateway(userAgent: 'AbyssalTest/1.0');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      final path = req.uri.path;
      final res = req.response;
      switch (path) {
        case '/ok':
          res.headers.contentType = ContentType.text;
          res.write('hola ${req.headers.value('user-agent')}');
        case '/redir':
          res.statusCode = 302;
          res.headers.set('location', '/ok');
        case '/big':
          res.add(List<int>.filled(10000, 1));
        case '/slow':
          await Future<void>.delayed(const Duration(seconds: 2));
          res.write('tarde');
        case '/img':
          res.headers.contentType = ContentType('image', 'jpeg');
          res.add(List<int>.filled(3000, 9));
        case '/feed.xml':
          res.headers.contentType = ContentType('application', 'rss+xml');
          res.write(feed);
        default:
          res.statusCode = 404;
          res.write('no');
      }
      await res.close();
    });
  });
  tearDown(() async {
    gw.close();
    await server.close(force: true);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('DartIoHttpGateway (servidor local real)', () {
    test('GET devuelve cuerpo, cabeceras y respeta el User-Agent', () async {
      final r = await gw.get(Uri.parse('$base/ok'));
      expect(r.ok, isTrue);
      expect(r.text, equals('hola AbyssalTest/1.0'));
      expect(r.contentType, contains('text/plain'));
    });

    test('sigue redirecciones y expone la URL final', () async {
      final r = await gw.get(Uri.parse('$base/redir'));
      expect(r.status, equals(200));
      expect(r.url.path, equals('/ok'));
    });

    test('404 no lanza: devuelve la respuesta con ok=false', () async {
      final r = await gw.get(Uri.parse('$base/nada'));
      expect(r.status, equals(404));
      expect(r.ok, isFalse);
    });

    test('maxBytes corta respuestas demasiado grandes', () async {
      var failure = '';
      try {
        await gw.get(Uri.parse('$base/big'), maxBytes: 1000);
      } on HttpFailure catch (e) {
        failure = e.message;
      }
      expect(failure, contains('mayor de 1000'));
    });

    test('timeout → HttpFailure(timeout: true)', () async {
      HttpFailure? f;
      try {
        await gw.get(Uri.parse('$base/slow'), timeout: const Duration(milliseconds: 300));
      } on HttpFailure catch (e) {
        f = e;
      }
      expect(f, isNotNull);
      expect(f!.timeout, isTrue);
    });

    test('conexión rechazada → HttpFailure (no excepción cruda)', () async {
      var threw = false;
      try {
        await gw.get(Uri.parse('http://127.0.0.1:1/x'), timeout: const Duration(seconds: 2));
      } on HttpFailure {
        threw = true;
      }
      expect(threw, isTrue);
    });

    test('download escribe el archivo, devuelve bytes y no deja .part', () async {
      final f = File('${tmp.path}/a/b/img.jpg');
      final n = await gw.download(Uri.parse('$base/img'), f);
      expect(n, equals(3000));
      expect(f.lengthSync(), equals(3000));
      expect(File('${f.path}.part').existsSync(), isFalse);
    });

    test('download: límite, 404 y fallo no dejan archivos a medias', () async {
      final f = File('${tmp.path}/x.jpg');
      var msg = '';
      try {
        await gw.download(Uri.parse('$base/img'), f, maxBytes: 100);
      } on HttpFailure catch (e) {
        msg = e.message;
      }
      expect(msg, contains('límite'));
      expect(f.existsSync(), isFalse);
      msg = '';
      try {
        await gw.download(Uri.parse('$base/nada'), f);
      } on HttpFailure catch (e) {
        msg = e.message;
      }
      expect(msg, contains('404'));
      expect(Directory(tmp.path).listSync().whereType<File>().where((x) => x.path.endsWith('.part')), isEmpty);
    });
  });

  group('extremo a extremo con red real local', () {
    test('el registro detecta un RSS servido por HTTP de verdad', () async {
      final reg = AdapterRegistry(http: gw);
      reg.register(const RssAdapter());
      reg.register(const JsonListingAdapter());
      final det = await reg.detect('$base/feed.xml');
      expect(det.found, isTrue);
      expect(det.descriptor!.adapterId, equals('rss'));
      expect(det.descriptor!.name, equals('Local'));
      expect(det.result!.items, hasLength(2));
    });

    test('la Bóveda descarga de verdad con el gateway real', () async {
      final vault = OfflineVaultManager(http: gw, config: VaultConfig(cacheDir: Directory('${tmp.path}/c'), vaultDir: Directory('${tmp.path}/v')));
      await vault.init();
      final it = AbyssalItem(
          id: 'real', sourceId: 's', adapterId: 'x', sourceName: 'S', title: 'T', canonicalUrl: '$base/p', format: ContentFormat.gallery,
          fetchedAt: DateTime.utc(2026, 12, 16), thumbnail: MediaRef(url: '$base/img'), pages: [MediaRef(url: '$base/img?2')]);
      final r = await vault.vaultItem(it);
      expect(r.status, equals(VaultStatus.complete));
      expect(r.bytes, equals(6000));
    });
  });
}
