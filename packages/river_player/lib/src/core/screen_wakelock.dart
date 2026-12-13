import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Changing the screen flag only applies while the player has an Android window.
Future<void> setPlaybackScreenAwake(bool enabled) async {
  try {
    await WakelockPlus.toggle(enable: enabled);
  } catch (error, stack) {
    // Pigeon sends the Java class name as the code. R8 renames it in releases.
    if (error is PlatformException &&
        (error.code == 'NoActivityException' ||
            error.message
                    ?.endsWith('wakelock requires a foreground activity') ==
                true)) {
      return;
    }
    FlutterError.reportError(FlutterErrorDetails(
      exception: error,
      stack: stack,
      library: 'river_player',
      context: ErrorDescription('while setting the playback screen wake lock'),
    ));
  }
}
