import 'package:abyssal/engine/core/hash.dart';
import 'package:abyssal/engine/models/abyssal_item.dart';
import 'package:abyssal/engine/models/source_descriptor.dart';
import 'package:flutter_test/flutter_test.dart';

AbyssalItem sample({ContentFormat f = ContentFormat.gallery}) => AbyssalItem.create(
      sourceId: 's1',
      adapterId: 'rss',
      sourceName: 'Fuente',
      title: 'Hola',
      canonicalUrl: 'https://x.test/a',
      format: f,
      fetchedAt: DateTime.utc(2026, 12, 16),
      author: 'ana',
      thumbnail: const MediaRef(url: 'https://x.test/t.jpg', width: 400, height: 300),
      pages: const [MediaRef(url: 'https://x.test/1.jpg'), MediaRef(url: 'https://x.test/2.jpg')],
      tags: {'a', 'b'},
      publishedAt: DateTime.utc(2026, 12, 15),
    );

void main() {
  group('stableId', () {
    test('vectores FNV-1a 64 conocidos', () {
      expect(stableId(''), equals('cbf29ce484222325'));
      expect(stableId('a'), equals('af63dc4c8601ec8c'));
      expect(stableId('foobar'), equals('85944171f73967e8'));
    });
    test('es estable y distingue entradas', () {
      expect(stableId('https://x.test/a'), equals(stableId('https://x.test/a')));
      expect(stableId('a|b'), isNot(equals(stableId('a|c'))));
      expect(stableId('ñandú ✓').length, equals(16));
    });
  });

  group('AbyssalItem', () {
    test('relación de aspecto por defecto según formato', () {
      expect(ContentFormat.video16x9.defaultAspect, closeTo(1.7778, 0.001));
      expect(ContentFormat.video9x16.defaultAspect, closeTo(0.5625, 0.001));
      expect(sample(f: ContentFormat.video9x16).aspectRatio, closeTo(0.5625, 0.001));
      expect(sample(f: ContentFormat.comicChapter).aspectRatio, closeTo(0.7, 0.001));
    });
    test('classifyVideo por dimensiones o pista', () {
      expect(ContentFormatX.classifyVideo(width: 1080, height: 1920), equals(ContentFormat.video9x16));
      expect(ContentFormatX.classifyVideo(width: 1920, height: 1080), equals(ContentFormat.video16x9));
      expect(ContentFormatX.classifyVideo(shortHint: true), equals(ContentFormat.video9x16));
      expect(ContentFormatX.classifyVideo(), equals(ContentFormat.video16x9));
    });
    test('id estable por (fuente, url) y estado offline por defecto', () {
      final a = sample();
      final b = sample();
      expect(a.id, equals(b.id));
      expect(a.offline, equals(OfflineState.onlineOnly));
      expect(a.affinity, equals(0.5));
      expect(a.isOfflineCapable, isFalse);
    });
    test('toJson/fromJson conserva todo', () {
      final a = sample().copyWith(offline: OfflineState.vaulted, affinity: 0.8);
      final b = AbyssalItem.fromJson(a.toJson());
      expect(b.id, equals(a.id));
      expect(b.format, equals(ContentFormat.gallery));
      expect(b.offline, equals(OfflineState.vaulted));
      expect(b.affinity, closeTo(0.8, 1e-9));
      expect(b.pages.map((p) => p.url).toList(), equals(['https://x.test/1.jpg', 'https://x.test/2.jpg']));
      expect(b.thumbnail!.aspect, closeTo(4 / 3, 1e-9));
      expect(b.tags, equals({'a', 'b'}));
      expect(b.publishedAt, equals(DateTime.utc(2026, 12, 15)));
    });
    test('copyWith(format) recalcula el aspecto si no se da', () {
      final a = sample(f: ContentFormat.gallery).copyWith(format: ContentFormat.video9x16);
      expect(a.aspectRatio, closeTo(0.5625, 0.001));
    });
  });

  group('SourceDescriptor', () {
    test('roundtrip', () {
      const d = SourceDescriptor(id: 'x', adapterId: 'rss', url: 'https://a.test', endpoint: 'https://a.test/feed', name: 'A', weight: 1.5, params: {'k': 1});
      final e = SourceDescriptor.fromJson(d.toJson());
      expect(e.endpoint, equals('https://a.test/feed'));
      expect(e.weight, equals(1.5));
      expect(e.params['k'], equals(1));
      expect(e.copyWith(enabled: false).enabled, isFalse);
    });
  });
}
