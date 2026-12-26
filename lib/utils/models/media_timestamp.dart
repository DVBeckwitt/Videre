/// Playback clocks shared by chapter detection and inline seek links.
abstract final class MediaTimestamp {
  static const pattern = r'\d{1,10}:[0-5]\d(?::[0-5]\d)?';
  static const wrappedPattern =
      '(?:\\[$pattern\\]|\\($pattern\\)|【$pattern】|［$pattern］|（$pattern）)';
  static final plainClock = RegExp('^$pattern\$');
  static final clockLabel = RegExp('^(?:$pattern|$wrappedPattern)\$');
  static const _divider = r'[-–—|｜]';
  static final leadingLabelClock =
      RegExp('^($wrappedPattern|$pattern(?=\\s|$_divider|:(?!\\d)))'
          '\\s*(?:(?:$_divider|:)\\s*)?');
  static final possibleClock =
      RegExp(r'[0-9٠-٩۰-۹０-９](?:[:：]|&#58;|&colon;)[0-9٠-٩۰-۹０-９]');
  static final _inlineClock = RegExp(r'^\d{1,10}:(?:[0-5]?\d:)?[0-5]\d$');
  static final _glyphs = RegExp(r'[٠-٩۰-۹０-９：]');
  static final _layoutMarks = RegExp(
      r'[\u061c\u200b\u200e\u200f\u202a-\u202e\u2060\u2066-\u2069\ufeff]');

  static String stripLayout(String text) =>
      text.replaceAll(_layoutMarks, '').trim();

  // Keep offsets stable for titles and links. Each digit block starts at
  // a multiple of 16, so each substitution still occupies one code unit.
  static String normalize(String text) => text.replaceAllMapped(
      _glyphs,
      (match) =>
          match[0] == '：' ? ':' : (match[0]!.codeUnitAt(0) % 16).toString());

  /// Links and search also accept a single-digit minute in 1:2:03.
  static Duration? tryParseNormalized(String text) =>
      _inlineClock.hasMatch(text) ? fromClock(text) : null;

  /// Only pass clocks whose fields were validated by the caller.
  static Duration? fromClock(String clock) {
    final seconds = clock.split(':').fold(0,
        (total, part) => total * Duration.secondsPerMinute + int.parse(part));
    return fromSeconds(seconds.toDouble());
  }

  static Duration? fromSeconds(double? seconds) {
    if (seconds == null || !seconds.isFinite || seconds.isNegative) return null;
    final milliseconds = seconds * Duration.millisecondsPerSecond;
    // Duration stores signed 64-bit microseconds.
    if (milliseconds >
        0x7fffffffffffffff ~/ Duration.microsecondsPerMillisecond) {
      return null;
    }
    return Duration(milliseconds: milliseconds.round());
  }
}
