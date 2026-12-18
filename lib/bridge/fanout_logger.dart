import 'dart:async';

import 'package:abyssal/engine.dart';
import 'package:flutter/foundation.dart';

class LogLine {
  final DateTime at;
  final LogLevel level;
  final String tag;
  final String message;
  const LogLine(this.at, this.level, this.tag, this.message);
  String get text => '[$tag] $message';
}

/// Logger del motor: guarda las últimas líneas (para el panel de depuración) y reenvía a otro destino
/// (el Log general de la app).
class FanoutLogger extends ChangeNotifier implements EngineLogger {
  FanoutLogger({this.forward, this.capacity = 300});

  final void Function(LogLevel level, String tag, String message)? forward;
  final int capacity;
  final List<LogLine> lines = [];
  Timer? _t;

  @override
  void log(LogLevel level, String tag, String message) {
    lines.add(LogLine(DateTime.now(), level, tag, message));
    if (lines.length > capacity) lines.removeAt(0);
    forward?.call(level, tag, message);
    _t ??= Timer(const Duration(milliseconds: 250), () {
      _t = null;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }
}
