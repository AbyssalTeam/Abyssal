import 'package:abyssal/engine/core/hash.dart';

/// Formato normalizado del contenido. El feed es plano: el formato NO es una categoría de navegación,
/// solo dice cómo se renderiza y con qué relación de aspecto.
enum ContentFormat { video16x9, video9x16, comicChapter, gallery, textPost }

/// Estado offline de un item.
enum OfflineState { onlineOnly, wifiCached, vaulted }

enum MediaKind {
  image,
  video, // archivo directo (mp4/webm)
  hls, // lista m3u8
  embed, // iframe de reproductor (YouTube, Vimeo…)
  page, // la propia página cargada en WebView
}

extension ContentFormatX on ContentFormat {
  bool get isVideo => this == ContentFormat.video16x9 || this == ContentFormat.video9x16;

  /// Relación de aspecto (ancho/alto) por defecto cuando la fuente no la declara.
  double get defaultAspect {
    switch (this) {
      case ContentFormat.video16x9:
        return 16 / 9;
      case ContentFormat.video9x16:
        return 9 / 16;
      case ContentFormat.comicChapter:
        return 0.70; // página de cómic/manga típica
      case ContentFormat.gallery:
        return 1.0;
      case ContentFormat.textPost:
        return 1.0;
    }
  }

  String get label {
    switch (this) {
      case ContentFormat.video16x9:
      case ContentFormat.video9x16:
        return 'VÍDEO';
      case ContentFormat.comicChapter:
        return 'CÓMIC';
      case ContentFormat.gallery:
        return 'GALERÍA';
      case ContentFormat.textPost:
        return 'TEXTO';
    }
  }

  /// Clasifica un vídeo por sus dimensiones; si no se conocen usa `shortHint`.
  static ContentFormat classifyVideo({int? width, int? height, bool shortHint = false}) {
    if (width != null && height != null && width > 0 && height > 0) {
      return height > width ? ContentFormat.video9x16 : ContentFormat.video16x9;
    }
    return shortHint ? ContentFormat.video9x16 : ContentFormat.video16x9;
  }
}

/// Referencia a un recurso multimedia (imagen, vídeo, embed…).
class MediaRef {
  final String url;
  final MediaKind kind;
  final int? width;
  final int? height;

  /// Ruta local si el recurso está en caché Wi-Fi o en la Bóveda.
  final String? localPath;

  /// Para embeds: proveedor ('youtube', 'tiktok', 'vimeo'…) e id dentro del proveedor.
  final String? provider;
  final String? providerId;

  const MediaRef({
    required this.url,
    this.kind = MediaKind.image,
    this.width,
    this.height,
    this.localPath,
    this.provider,
    this.providerId,
  });

  double? get aspect => (width != null && height != null && width! > 0 && height! > 0) ? width! / height! : null;

  MediaRef copyWith({String? url, MediaKind? kind, int? width, int? height, String? localPath, bool clearLocal = false}) =>
      MediaRef(
        url: url ?? this.url,
        kind: kind ?? this.kind,
        width: width ?? this.width,
        height: height ?? this.height,
        localPath: clearLocal ? null : (localPath ?? this.localPath),
        provider: provider,
        providerId: providerId,
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'kind': kind.name,
        if (width != null) 'w': width,
        if (height != null) 'h': height,
        if (localPath != null) 'local': localPath,
        if (provider != null) 'provider': provider,
        if (providerId != null) 'pid': providerId,
      };

  factory MediaRef.fromJson(Map<String, dynamic> j) => MediaRef(
        url: (j['url'] ?? '').toString(),
        kind: MediaKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => MediaKind.image),
        width: (j['w'] as num?)?.toInt(),
        height: (j['h'] as num?)?.toInt(),
        localPath: j['local']?.toString(),
        provider: j['provider']?.toString(),
        providerId: j['pid']?.toString(),
      );
}

/// Modelo normalizado ÚNICO para cualquier contenido, venga de donde venga.
class AbyssalItem {
  final String id;
  final String sourceId;
  final String adapterId;
  final String sourceName;
  final String title;
  final String canonicalUrl;
  final String? author;
  final String? body;
  final ContentFormat format;

  /// ancho / alto (16:9 ≈ 1.778 · 9:16 ≈ 0.5625).
  final double aspectRatio;
  final MediaRef? thumbnail;

  /// Reproducción (vídeo directo, HLS o embed). Null si no hay vídeo.
  final MediaRef? video;

  /// Secuencia ORDENADA de imágenes (capítulo de cómic o galería).
  final List<MediaRef> pages;
  final DateTime? publishedAt;
  final DateTime fetchedAt;
  final Set<String> tags;
  final OfflineState offline;

  /// 0..1 — afinidad local con las preferencias del usuario (0.5 = neutra). La calcula el mezclador.
  final double affinity;
  final Map<String, dynamic> extra;

  AbyssalItem({
    required this.id,
    required this.sourceId,
    required this.adapterId,
    required this.sourceName,
    required this.title,
    required this.canonicalUrl,
    required this.format,
    required this.fetchedAt,
    double? aspectRatio,
    this.author,
    this.body,
    this.thumbnail,
    this.video,
    this.pages = const [],
    this.publishedAt,
    this.tags = const {},
    this.offline = OfflineState.onlineOnly,
    this.affinity = 0.5,
    this.extra = const {},
  }) : aspectRatio = aspectRatio ?? format.defaultAspect;

  /// Construye un item con id estable derivado de (sourceId, url).
  factory AbyssalItem.create({
    required String sourceId,
    required String adapterId,
    required String sourceName,
    required String title,
    required String canonicalUrl,
    required ContentFormat format,
    required DateTime fetchedAt,
    String? stableKey,
    double? aspectRatio,
    String? author,
    String? body,
    MediaRef? thumbnail,
    MediaRef? video,
    List<MediaRef> pages = const [],
    DateTime? publishedAt,
    Set<String> tags = const {},
    Map<String, dynamic> extra = const {},
  }) =>
      AbyssalItem(
        id: stableId('$sourceId|${stableKey ?? canonicalUrl}'),
        sourceId: sourceId,
        adapterId: adapterId,
        sourceName: sourceName,
        title: title,
        canonicalUrl: canonicalUrl,
        format: format,
        fetchedAt: fetchedAt,
        aspectRatio: aspectRatio,
        author: author,
        body: body,
        thumbnail: thumbnail,
        video: video,
        pages: pages,
        publishedAt: publishedAt,
        tags: tags,
        extra: extra,
      );

  bool get hasMedia => thumbnail != null || video != null || pages.isNotEmpty;
  bool get isOfflineCapable => offline != OfflineState.onlineOnly;

  AbyssalItem copyWith({
    String? title,
    ContentFormat? format,
    double? aspectRatio,
    String? body,
    MediaRef? thumbnail,
    MediaRef? video,
    List<MediaRef>? pages,
    Set<String>? tags,
    OfflineState? offline,
    double? affinity,
    Map<String, dynamic>? extra,
  }) =>
      AbyssalItem(
        id: id,
        sourceId: sourceId,
        adapterId: adapterId,
        sourceName: sourceName,
        title: title ?? this.title,
        canonicalUrl: canonicalUrl,
        format: format ?? this.format,
        fetchedAt: fetchedAt,
        aspectRatio: aspectRatio ?? (format != null && format != this.format ? format.defaultAspect : this.aspectRatio),
        author: author,
        body: body ?? this.body,
        thumbnail: thumbnail ?? this.thumbnail,
        video: video ?? this.video,
        pages: pages ?? this.pages,
        publishedAt: publishedAt,
        tags: tags ?? this.tags,
        offline: offline ?? this.offline,
        affinity: affinity ?? this.affinity,
        extra: extra ?? this.extra,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceId': sourceId,
        'adapterId': adapterId,
        'sourceName': sourceName,
        'title': title,
        'url': canonicalUrl,
        'format': format.name,
        'aspect': aspectRatio,
        if (author != null) 'author': author,
        if (body != null) 'body': body,
        if (thumbnail != null) 'thumb': thumbnail!.toJson(),
        if (video != null) 'video': video!.toJson(),
        if (pages.isNotEmpty) 'pages': pages.map((p) => p.toJson()).toList(),
        if (publishedAt != null) 'published': publishedAt!.toIso8601String(),
        'fetched': fetchedAt.toIso8601String(),
        if (tags.isNotEmpty) 'tags': tags.toList(),
        'offline': offline.name,
        'affinity': affinity,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory AbyssalItem.fromJson(Map<String, dynamic> j) => AbyssalItem(
        id: (j['id'] ?? '').toString(),
        sourceId: (j['sourceId'] ?? '').toString(),
        adapterId: (j['adapterId'] ?? '').toString(),
        sourceName: (j['sourceName'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        canonicalUrl: (j['url'] ?? '').toString(),
        format: ContentFormat.values.firstWhere((f) => f.name == j['format'], orElse: () => ContentFormat.textPost),
        aspectRatio: (j['aspect'] as num?)?.toDouble(),
        author: j['author']?.toString(),
        body: j['body']?.toString(),
        thumbnail: j['thumb'] is Map ? MediaRef.fromJson(Map<String, dynamic>.from(j['thumb'] as Map)) : null,
        video: j['video'] is Map ? MediaRef.fromJson(Map<String, dynamic>.from(j['video'] as Map)) : null,
        pages: ((j['pages'] as List?) ?? const [])
            .map((e) => MediaRef.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        publishedAt: DateTime.tryParse((j['published'] ?? '').toString()),
        fetchedAt: DateTime.tryParse((j['fetched'] ?? '').toString()) ?? DateTime.fromMillisecondsSinceEpoch(0),
        tags: ((j['tags'] as List?) ?? const []).map((e) => e.toString()).toSet(),
        offline: OfflineState.values.firstWhere((o) => o.name == j['offline'], orElse: () => OfflineState.onlineOnly),
        affinity: (j['affinity'] as num?)?.toDouble() ?? 0.5,
        extra: Map<String, dynamic>.from((j['extra'] as Map?) ?? const {}),
      );

  @override
  String toString() => 'AbyssalItem(${format.name} "$title" $id)';
}
