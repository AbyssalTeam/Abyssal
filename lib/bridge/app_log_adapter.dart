import 'package:abyssal/core/log.dart';
import 'package:abyssal/engine.dart';

/// Los logs del motor aparecen en la pestaña Log de la app (misma tubería que el resto).
class AppLogAdapter implements EngineLogger {
  const AppLogAdapter();

  @override
  void log(LogLevel level, String tag, String message) {
    switch (level) {
      case LogLevel.debug:
        Log.I.d(tag, message);
      case LogLevel.info:
        Log.I.i(tag, message);
      case LogLevel.warn:
        Log.I.w(tag, message);
      case LogLevel.error:
        Log.I.e(tag, message);
    }
  }
}
