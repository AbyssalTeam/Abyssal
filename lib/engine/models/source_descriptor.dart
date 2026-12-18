/// Configuración persistible de una fuente concreta (qué adaptador la lee y con qué parámetros).
class SourceDescriptor {
  final String id;
  final String adapterId;

  /// URL que pegó el usuario.
  final String url;

  /// URL real que consulta el adaptador (feed resuelto, endpoint de API…).
  final String endpoint;
  final String name;
  final bool enabled;

  /// Peso local de la fuente en el mezclador (1.0 = neutro).
  final double weight;
  final Map<String, dynamic> params;

  const SourceDescriptor({
    required this.id,
    required this.adapterId,
    required this.url,
    required this.endpoint,
    required this.name,
    this.enabled = true,
    this.weight = 1.0,
    this.params = const {},
  });

  SourceDescriptor copyWith({String? name, String? endpoint, bool? enabled, double? weight, Map<String, dynamic>? params}) =>
      SourceDescriptor(
        id: id,
        adapterId: adapterId,
        url: url,
        endpoint: endpoint ?? this.endpoint,
        name: name ?? this.name,
        enabled: enabled ?? this.enabled,
        weight: weight ?? this.weight,
        params: params ?? this.params,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'adapter': adapterId,
        'url': url,
        'endpoint': endpoint,
        'name': name,
        'enabled': enabled,
        'weight': weight,
        if (params.isNotEmpty) 'params': params,
      };

  factory SourceDescriptor.fromJson(Map<String, dynamic> j) => SourceDescriptor(
        id: (j['id'] ?? '').toString(),
        adapterId: (j['adapter'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
        endpoint: (j['endpoint'] ?? j['url'] ?? '').toString(),
        name: (j['name'] ?? 'Fuente').toString(),
        enabled: j['enabled'] != false,
        weight: (j['weight'] as num?)?.toDouble() ?? 1.0,
        params: Map<String, dynamic>.from((j['params'] as Map?) ?? const {}),
      );
}
