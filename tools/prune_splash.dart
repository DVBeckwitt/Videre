import 'dart:io';

import 'package:crypto/crypto.dart';

/// Android falls back to the default drawable at the same density in night
/// mode. The generator also emits a night copy when both themes use one icon.
void main() {
  const res = 'android/app/src/main/res';
  for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
    final icon = '$density/android12splash.png';
    final fallback = File('$res/drawable-$icon');
    final night = File('$res/drawable-night-$icon');
    if (fallback.existsSync() &&
        night.existsSync() &&
        sha256.convert(fallback.readAsBytesSync()) ==
            sha256.convert(night.readAsBytesSync())) {
      night.deleteSync();
    }
  }
}
