import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class HttpResponse {
  final int status;
  final Uint8List bodyBytes;
  final Map<String, String> headers;
  final Uri url;
  HttpResponse(this.status, this.bodyBytes, this.headers, this.url);

  bool get ok => status >= 200 && status < 300;
  String get text => utf8.decode(bodyBytes, allowMalformed: true);
  String get contentType => (headers['content-type'] ?? '').toLowerCase();
}

class HttpFailure implements Exception {
  final String message;
  final bool timeout;
  HttpFailure(this.message, {this.timeout = false});
  @override
  String toString() => 'HttpFailure($message)';
}

/// Puerto de red del motor. Los adaptadores nunca usan `dart:io` ni `package:http` directamente,
/// así que en tests se sustituye por un falso.
abstract class HttpGateway {
  Future<HttpResponse> get(
    Uri url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
    int maxBytes = 8 * 1024 * 1024,
  });

  /// Descarga en streaming a un archivo. Devuelve los bytes escritos.
  Future<int> download(
    Uri url,
    File dest, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 60),
    int? maxBytes,
  });
}

/// Implementación real con `dart:io` (sin paquetes externos).
class DartIoHttpGateway implements HttpGateway {
  static const defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  final String userAgent;
  final HttpClient _client = HttpClient();
  DartIoHttpGateway({this.userAgent = defaultUserAgent}) {
    _client.connectionTimeout = const Duration(seconds: 10);
  }

  Future<HttpClientResponse> _open(Uri url, Map<String, String>? headers, Duration timeout) async {
    final req = await _client.getUrl(url).timeout(timeout);
    req.followRedirects = true;
    req.maxRedirects = 6;
    req.headers.set(HttpHeaders.userAgentHeader, userAgent);
    req.headers.set(HttpHeaders.acceptHeader, '*/*');
    req.headers.set(HttpHeaders.acceptLanguageHeader, 'en-US,en;q=0.8');
    headers?.forEach((k, v) => req.headers.set(k, v));
    return req.close().timeout(timeout);
  }

  @override
  Future<HttpResponse> get(Uri url,
      {Map<String, String>? headers, Duration timeout = const Duration(seconds: 12), int maxBytes = 8 * 1024 * 1024}) async {
    try {
      final res = await _open(url, headers, timeout);
      final b = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in res.timeout(timeout)) {
        total += chunk.length;
        if (total > maxBytes) {
          throw HttpFailure('respuesta mayor de $maxBytes bytes');
        }
        b.add(chunk);
      }
      final h = <String, String>{};
      res.headers.forEach((k, v) => h[k.toLowerCase()] = v.join(', '));
      var finalUrl = url;
      for (final r in res.redirects) {
        finalUrl = finalUrl.resolveUri(r.location);
      }
      return HttpResponse(res.statusCode, b.takeBytes(), h, finalUrl);
    } on TimeoutException {
      throw HttpFailure('timeout (${timeout.inSeconds}s)', timeout: true);
    } on SocketException catch (e) {
      throw HttpFailure('socket: ${e.message}');
    } on HandshakeException catch (e) {
      throw HttpFailure('tls: ${e.message}');
    } on HttpException catch (e) {
      throw HttpFailure('http: ${e.message}');
    }
  }

  @override
  Future<int> download(Uri url, File dest,
      {Map<String, String>? headers, Duration timeout = const Duration(seconds: 60), int? maxBytes}) async {
    final tmp = File('${dest.path}.part');
    IOSink? sink;
    try {
      final res = await _open(url, headers, timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain<void>();
        throw HttpFailure('HTTP ${res.statusCode}');
      }
      final declared = res.contentLength;
      if (maxBytes != null && declared > maxBytes) {
        await res.drain<void>();
        throw HttpFailure('archivo de $declared bytes supera el límite $maxBytes');
      }
      await dest.parent.create(recursive: true);
      sink = tmp.openWrite();
      var total = 0;
      await for (final chunk in res.timeout(timeout)) {
        total += chunk.length;
        if (maxBytes != null && total > maxBytes) throw HttpFailure('supera el límite $maxBytes');
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      await tmp.rename(dest.path);
      return total;
    } on TimeoutException {
      throw HttpFailure('timeout (${timeout.inSeconds}s)', timeout: true);
    } on SocketException catch (e) {
      throw HttpFailure('socket: ${e.message}');
    } finally {
      await sink?.close();
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
    }
  }

  void close() => _client.close(force: true);
}
