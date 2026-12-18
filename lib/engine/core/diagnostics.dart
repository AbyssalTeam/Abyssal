enum LogLevel { debug, info, warn, error }

/// Salida de logs del motor. La app puede conectarla a su propio sistema de logs.
abstract class EngineLogger {
  void log(LogLevel level, String tag, String message);
}

class NullLogger implements EngineLogger {
  const NullLogger();
  @override
  void log(LogLevel level, String tag, String message) {}
}

/// Logger en memoria (tests / CLI).
class MemoryLogger implements EngineLogger {
  final List<String> lines = [];
  final void Function(String line)? echo;
  MemoryLogger({this.echo});
  @override
  void log(LogLevel level, String tag, String message) {
    final l = '${level.name.toUpperCase().padRight(5)} [$tag] $message';
    lines.add(l);
    echo?.call(l);
  }
}

/// Registro de una consulta de un conector (para la telemetría por conector).
class ConnectorReport {
  final String connectorId;
  final String sourceId;
  final String url;
  final DateTime at;
  final int? httpStatus;
  final int bytes;
  final int requests;
  final int items;
  final int parseErrors;
  final int millis;
  final String? error;

  const ConnectorReport({
    required this.connectorId,
    required this.sourceId,
    required this.url,
    required this.at,
    this.httpStatus,
    this.bytes = 0,
    this.requests = 0,
    this.items = 0,
    this.parseErrors = 0,
    this.millis = 0,
    this.error,
  });

  bool get ok => error == null && items > 0;

  Map<String, dynamic> toJson() => {
        'connector': connectorId,
        'source': sourceId,
        'url': url,
        'at': at.toIso8601String(),
        'status': httpStatus,
        'bytes': bytes,
        'requests': requests,
        'items': items,
        'parseErrors': parseErrors,
        'ms': millis,
        'error': error,
      };
}

/// Quien recibe los informes de los conectores (lo implementa SessionTracker).
abstract class ConnectorLogSink {
  void report(ConnectorReport r);
}

class NullSink implements ConnectorLogSink {
  const NullSink();
  @override
  void report(ConnectorReport r) {}
}
