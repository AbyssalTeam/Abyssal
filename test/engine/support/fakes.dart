import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:abyssal/engine/core/clock.dart';
import 'package:abyssal/engine/core/http_gateway.dart';

class FakeResp {
  final int status;
  final List<int> body;
  final Map<String, String> headers;
  const FakeResp(this.status, this.body, this.headers);
  factory FakeResp.html(String s, {int status = 200}) => FakeResp(status, utf8.encode(s), {'content-type': 'text/html; charset=utf-8'});
  factory FakeResp.xml(String s) => FakeResp(200, utf8.encode(s), {'content-type': 'application/xml'});
  factory FakeResp.json(Object o) => FakeResp(200, utf8.encode(jsonEncode(o)), {'content-type': 'application/json'});
  factory FakeResp.bytes(int n) => FakeResp(200, List<int>.filled(n, 7), {'content-type': 'image/jpeg'});
}

/// Red falsa: responde según un mapa url → respuesta; todo lo demás es 404. Cuenta las llamadas.
class FakeHttpGateway implements HttpGateway {
  final Map<String, FakeResp> routes;
  final Set<String> failUrls = {};
  final List<String> gets = [];
  final List<String> downloads = [];
  FakeHttpGateway([Map<String, FakeResp>? routes]) : routes = routes ?? {};

  static String _key(Uri u) => u.path.isEmpty && u.query.isEmpty ? '${u.toString()}/' : u.toString();

  @override
  Future<HttpResponse> get(Uri url, {Map<String, String>? headers, Duration timeout = const Duration(seconds: 12), int maxBytes = 8 * 1024 * 1024}) async {
    gets.add(url.toString());
    if (failUrls.contains(url.toString())) throw HttpFailure('fallo simulado');
    final r = routes[_key(url)];
    if (r == null) return HttpResponse(404, Uint8List(0), {'content-type': 'text/plain'}, url);
    if (r.body.length > maxBytes) throw HttpFailure('respuesta mayor de $maxBytes bytes');
    return HttpResponse(r.status, Uint8List.fromList(r.body), r.headers, url);
  }

  @override
  Future<int> download(Uri url, File dest, {Map<String, String>? headers, Duration timeout = const Duration(seconds: 60), int? maxBytes}) async {
    downloads.add(url.toString());
    if (failUrls.contains(url.toString())) throw HttpFailure('fallo simulado');
    final r = routes[url.toString()];
    if (r == null || r.status != 200) throw HttpFailure('HTTP ${r?.status ?? 404}');
    if (maxBytes != null && r.body.length > maxBytes) throw HttpFailure('supera el límite $maxBytes');
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(r.body);
    return r.body.length;
  }
}

class FakeClock implements Clock {
  DateTime t;
  FakeClock([DateTime? start]) : t = start ?? DateTime.utc(2026, 12, 16, 12);
  @override
  DateTime now() => t;
  void advance(Duration d) => t = t.add(d);
}
