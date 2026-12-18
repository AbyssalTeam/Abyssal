import 'dart:io';

import 'package:abyssal/engine/core/network.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/storage/offline_vault_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

late Directory tmp;
late FakeClock clock;
late FakeHttpGateway http;

AbyssalItem comic(String id, {int pages = 4, bool video = false}) => AbyssalItem(
      id: id, sourceId: 's', adapterId: 'html_comics', sourceName: 'S', title: 'Cap $id', canonicalUrl: 'https://c.test/$id',
      format: video ? ContentFormat.video16x9 : ContentFormat.comicChapter, fetchedAt: DateTime.utc(2026, 12, 16),
      thumbnail: MediaRef(url: 'https://img.test/$id/thumb.jpg'),
      pages: [for (var i = 1; i <= pages; i++) MediaRef(url: 'https://img.test/$id/p$i.jpg')],
      video: video ? MediaRef(url: 'https://img.test/$id/v.mp4', kind: MediaKind.video) : null,
    );

void serve(AbyssalItem it, {int size = 1000, bool video = false}) {
  http.routes[it.thumbnail!.url] = FakeResp.bytes(size);
  for (final p in it.pages) {
    http.routes[p.url] = FakeResp.bytes(size);
  }
  if (video) http.routes[it.video!.url] = FakeResp.bytes(size * 5);
}

OfflineVaultManager mgr({Directory? root, int limit = 200 * 1024 * 1024, bool auto = true}) {
  final r = root ?? tmp;
  return OfflineVaultManager(
    http: http,
    clock: clock,
    config: VaultConfig(cacheDir: Directory('${r.path}/cache'), vaultDir: Directory('${r.path}/vault'), wifiCacheLimitBytes: limit, autoCacheOnWifi: auto),
  );
}

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('abyssal_vault_');
    clock = FakeClock();
    http = FakeHttpGateway();
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('caché automática Wi-Fi', () {
    test('solo cachea con Wi-Fi; con datos móviles u offline no descarga nada', () async {
      final m = mgr();
      await m.init();
      final it = comic('a');
      serve(it);
      expect(await m.cacheItem(it, NetworkState.cellular), isFalse);
      expect(await m.cacheItem(it, NetworkState.offline), isFalse);
      expect(http.downloads, isEmpty);
      expect(m.stateOf('a'), equals(OfflineState.onlineOnly));
      expect(await m.cacheItem(it, NetworkState.wifi), isTrue);
      expect(m.stateOf('a'), equals(OfflineState.wifiCached));
    });

    test('cachea miniatura + primeras N páginas y decorate pone rutas locales', () async {
      final m = mgr();
      await m.init();
      final it = comic('a', pages: 6);
      serve(it);
      await m.cacheItem(it, NetworkState.wifi);
      expect(http.downloads, hasLength(4)); // miniatura + 3 páginas
      final d = m.decorate(it);
      expect(d.offline, equals(OfflineState.wifiCached));
      expect(File(d.thumbnail!.localPath!).existsSync(), isTrue);
      expect(d.pages[0].localPath, isNotNull);
      expect(d.pages[5].localPath, isNull);
    });

    test('desactivada por ajuste: no cachea', () async {
      final m = mgr(auto: false);
      await m.init();
      final it = comic('a');
      serve(it);
      expect(await m.cacheItem(it, NetworkState.wifi), isFalse);
    });

    test('respeta el límite de tamaño expulsando lo menos usado (LRU)', () async {
      final m = mgr(limit: 2500);
      await m.init();
      final items = [for (var i = 0; i < 4; i++) comic('i$i', pages: 0)];
      for (final it in items) {
        serve(it);
        await m.cacheItem(it, NetworkState.wifi);
        clock.advance(const Duration(minutes: 1));
      }
      final st = m.stats();
      expect(st.cacheBytes, lessThanOrEqualTo(2500));
      expect(m.stateOf('i0'), equals(OfflineState.onlineOnly)); // el más antiguo, expulsado
      expect(m.stateOf('i3'), equals(OfflineState.wifiCached));
    });

    test('un archivo grande que supera el máximo por recurso no se guarda', () async {
      final m = OfflineVaultManager(
          http: http, clock: clock, config: VaultConfig(cacheDir: Directory('${tmp.path}/c'), vaultDir: Directory('${tmp.path}/v'), maxCacheAssetBytes: 500));
      await m.init();
      final it = comic('big', pages: 0);
      serve(it, size: 1000);
      expect(await m.cacheItem(it, NetworkState.wifi), isFalse);
    });

    test('clearCache vacía todo; la Bóveda no se toca', () async {
      final m = mgr();
      await m.init();
      final a = comic('a', pages: 1), b = comic('b', pages: 1);
      serve(a);
      serve(b);
      await m.cacheItem(a, NetworkState.wifi);
      await m.vaultItem(b);
      await m.clearCache();
      expect(m.stateOf('a'), equals(OfflineState.onlineOnly));
      expect(m.stateOf('b'), equals(OfflineState.vaulted));
    });
  });

  group('Bóveda', () {
    test('descarga completa: miniatura, todas las páginas y vídeo directo', () async {
      final m = mgr();
      await m.init();
      final it = comic('v', pages: 5, video: true);
      serve(it, video: true);
      final progress = <int>[];
      final r = await m.vaultItem(it, onProgress: (p) => progress.add(p.done));
      expect(r.status, equals(VaultStatus.complete));
      expect(r.item.offline, equals(OfflineState.vaulted));
      expect(r.item.pages.every((p) => p.localPath != null && File(p.localPath!).existsSync()), isTrue);
      expect(File(r.item.video!.localPath!).existsSync(), isTrue);
      expect(progress.last, equals(7));
      expect(m.stats().vaultItems, equals(1));
      expect(m.vaultedItems().single.id, equals('v'));
    });

    test('parcial: falta una página → partial, sigue en la Bóveda y se puede reintentar', () async {
      final m = mgr();
      await m.init();
      final it = comic('p', pages: 3);
      serve(it);
      http.failUrls.add('https://img.test/p/p2.jpg');
      final r = await m.vaultItem(it);
      expect(r.status, equals(VaultStatus.partial));
      expect(r.missing, equals(1));
      expect(m.stateOf('p'), equals(OfflineState.vaulted));
      http.failUrls.clear();
      final again = await m.vaultItem(it);
      expect(again.status, equals(VaultStatus.complete));
      expect(again.missing, equals(0));
    });

    test('fallo total: no queda nada guardado', () async {
      final m = mgr();
      await m.init();
      final r = await m.vaultItem(comic('f', pages: 2));
      expect(r.status, equals(VaultStatus.failed));
      expect(m.stateOf('f'), equals(OfflineState.onlineOnly));
      expect(Directory('${tmp.path}/vault/f').existsSync(), isFalse);
    });

    test('reutiliza lo ya cacheado sin volver a descargarlo y vacía esa copia de la caché', () async {
      final m = mgr();
      await m.init();
      final it = comic('r', pages: 2);
      serve(it);
      await m.cacheItem(it, NetworkState.wifi);
      final before = http.downloads.length;
      await m.vaultItem(it);
      expect(http.downloads.length, equals(before));
      expect(m.stats().cacheAssets, equals(0));
    });

    test('unvault borra los archivos; el HLS no se descarga (solo se avisa)', () async {
      final m = mgr();
      await m.init();
      final it = AbyssalItem(
          id: 'h', sourceId: 's', adapterId: 'json', sourceName: 'S', title: 'HLS', canonicalUrl: 'https://c.test/h', format: ContentFormat.video9x16,
          fetchedAt: DateTime.utc(2026, 12, 16), thumbnail: const MediaRef(url: 'https://img.test/h/t.jpg'),
          video: const MediaRef(url: 'https://img.test/h/a.m3u8', kind: MediaKind.hls));
      http.routes['https://img.test/h/t.jpg'] = FakeResp.bytes(500);
      final r = await m.vaultItem(it);
      expect(r.status, equals(VaultStatus.complete));
      expect(r.notes.join(), contains('hls'));
      expect(http.downloads, equals(['https://img.test/h/t.jpg']));
      await m.unvault('h');
      expect(m.stateOf('h'), equals(OfflineState.onlineOnly));
      expect(Directory('${tmp.path}/vault/h').existsSync(), isFalse);
    });

    test('persistencia: otro manager sobre las mismas carpetas recupera estado y rutas', () async {
      final m1 = mgr();
      await m1.init();
      final it = comic('keep', pages: 2);
      serve(it);
      await m1.vaultItem(it);
      final c = comic('cache1', pages: 0);
      serve(c);
      await m1.cacheItem(c, NetworkState.wifi);

      final m2 = mgr();
      await m2.init();
      expect(m2.stateOf('keep'), equals(OfflineState.vaulted));
      expect(m2.stateOf('cache1'), equals(OfflineState.wifiCached));
      expect(File(m2.decorate(it).pages.first.localPath!).existsSync(), isTrue);
    });
  });

  group('exportar / importar .json', () {
    test('roundtrip: metadatos sin rutas locales; importar no duplica; rehidratar descarga de nuevo', () async {
      final a = mgr(root: Directory('${tmp.path}/A')..createSync(recursive: true));
      await a.init();
      final it = comic('x', pages: 3);
      serve(it);
      await a.vaultItem(it);
      final json = a.exportJson();
      expect(json, contains('abyssal-vault'));
      expect(json, isNot(contains(tmp.path))); // sin rutas del dispositivo

      final b = mgr(root: Directory('${tmp.path}/B')..createSync(recursive: true));
      await b.init();
      final rep = await b.importJson(json);
      expect(rep.added, equals(1));
      expect(b.stateOf('x'), equals(OfflineState.onlineOnly)); // aún sin binarios
      final dup = await b.importJson(json);
      expect(dup.added, equals(0));
      expect(dup.skipped, equals(1));
      final re = await b.importJson(json.replaceAll('"id": "x"', '"id": "x"'), rehydrate: true);
      expect(re.rehydrated, equals(1));
      expect(b.stateOf('x'), equals(OfflineState.vaulted));
      expect(File(b.decorate(it).pages.first.localPath!).existsSync(), isTrue);
    });

    test('JSON inválido lanza FormatException', () async {
      final m = mgr();
      await m.init();
      var threw = false;
      try {
        await m.importJson('[1,2]');
      } on FormatException {
        threw = true;
      }
      expect(threw, isTrue);
    });
  });
}
