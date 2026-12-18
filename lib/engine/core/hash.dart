/// Hash FNV-1a de 64 bits → 16 caracteres hex. Estable entre versiones de Dart y plataformas
/// (a diferencia de `String.hashCode`) y sin dependencias externas. Se usa para ids y nombres de archivo.
final BigInt _offset = BigInt.parse('cbf29ce484222325', radix: 16);
final BigInt _prime = BigInt.parse('100000001b3', radix: 16);
final BigInt _mask64 = BigInt.parse('ffffffffffffffff', radix: 16);

String stableId(String input) {
  var h = _offset;
  for (final b in utf8Bytes(input)) {
    h ^= BigInt.from(b);
    h = (h * _prime) & _mask64;
  }
  return h.toRadixString(16).padLeft(16, '0');
}

List<int> utf8Bytes(String s) {
  final out = <int>[];
  for (final r in s.runes) {
    if (r < 0x80) {
      out.add(r);
    } else if (r < 0x800) {
      out
        ..add(0xC0 | (r >> 6))
        ..add(0x80 | (r & 0x3F));
    } else if (r < 0x10000) {
      out
        ..add(0xE0 | (r >> 12))
        ..add(0x80 | ((r >> 6) & 0x3F))
        ..add(0x80 | (r & 0x3F));
    } else {
      out
        ..add(0xF0 | (r >> 18))
        ..add(0x80 | ((r >> 12) & 0x3F))
        ..add(0x80 | ((r >> 6) & 0x3F))
        ..add(0x80 | (r & 0x3F));
    }
  }
  return out;
}
