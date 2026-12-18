import 'dart:math' as math;

import 'package:abyssal/engine/models/abyssal_item.dart';

enum Interaction { view, skip, like, unlike, share, open, vault, unvault }

/// Preferencias APRENDIDAS LOCALMENTE a partir de la interacción (nada sale del dispositivo).
/// Guarda un sesgo por formato, fuente, etiqueta y autor; la afinidad de un item es una
/// sigmoide de la suma de sesgos (0.5 = neutra).
class PreferenceModel {
  final Map<String, double> sourceBias;
  final Map<String, double> formatBias;
  final Map<String, double> tagBias;
  final Map<String, double> authorBias;
  static const double maxBias = 2.0;

  PreferenceModel({
    Map<String, double>? sourceBias,
    Map<String, double>? formatBias,
    Map<String, double>? tagBias,
    Map<String, double>? authorBias,
  })  : sourceBias = sourceBias ?? {},
        formatBias = formatBias ?? {},
        tagBias = tagBias ?? {},
        authorBias = authorBias ?? {};

  static double deltaFor(Interaction i, {Duration? dwell}) {
    switch (i) {
      case Interaction.like:
        return 0.35;
      case Interaction.unlike:
        return -0.25;
      case Interaction.share:
        return 0.40;
      case Interaction.open:
        return 0.15;
      case Interaction.vault:
        return 0.60;
      case Interaction.unvault:
        return -0.30;
      case Interaction.skip:
        return -0.12;
      case Interaction.view:
        if (dwell == null) return 0;
        if (dwell >= const Duration(seconds: 8)) return 0.08;
        if (dwell < const Duration(milliseconds: 1200)) return -0.05;
        return 0;
    }
  }

  double _clamp(double v) => v.clamp(-maxBias, maxBias).toDouble();

  void _bump(Map<String, double> m, String key, double d) => m[key] = _clamp((m[key] ?? 0) + d);

  double rawScore(AbyssalItem it) {
    var s = (formatBias[it.format.name] ?? 0) + (sourceBias[it.sourceId] ?? 0);
    if (it.tags.isNotEmpty) {
      s += it.tags.map((t) => tagBias[t] ?? 0).reduce((a, b) => a + b) / it.tags.length;
    }
    final a = it.author;
    if (a != null) s += authorBias[a] ?? 0;
    return s;
  }

  /// 0..1 (0.5 = neutra).
  double affinityOf(AbyssalItem it) => 1 / (1 + math.exp(-rawScore(it)));

  void apply(Interaction i, AbyssalItem it, {Duration? dwell}) {
    final d = deltaFor(i, dwell: dwell);
    if (d == 0) return;
    _bump(formatBias, it.format.name, d * 0.6);
    _bump(sourceBias, it.sourceId, d * 0.5);
    for (final t in it.tags) {
      _bump(tagBias, t, d * 0.8);
    }
    final a = it.author;
    if (a != null) _bump(authorBias, a, d * 0.4);
  }

  /// Olvido gradual: acerca todos los sesgos a 0.
  void decay([double factor = 0.98]) {
    for (final m in [sourceBias, formatBias, tagBias, authorBias]) {
      m.updateAll((_, v) => v * factor);
      m.removeWhere((_, v) => v.abs() < 0.01);
    }
  }

  Map<String, dynamic> toJson() => {'source': sourceBias, 'format': formatBias, 'tag': tagBias, 'author': authorBias};

  factory PreferenceModel.fromJson(Map<String, dynamic> j) {
    Map<String, double> m(dynamic v) => {for (final e in ((v as Map?) ?? const {}).entries) e.key.toString(): (e.value as num).toDouble()};
    return PreferenceModel(sourceBias: m(j['source']), formatBias: m(j['format']), tagBias: m(j['tag']), authorBias: m(j['author']));
  }
}
