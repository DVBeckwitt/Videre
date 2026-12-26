import 'package:flutter_linkify/flutter_linkify.dart';

import 'media_timestamp.dart';

class TimestampLinkifier extends Linkifier {
  const TimestampLinkifier();

  // Keep malformed and oversized fields together so 1:63:12 cannot
  // accidentally turn into a tappable 63:12 or 3:12.
  static final _numbers = RegExp(r'\d+(?::\d+)*');

  @override
  List<LinkifyElement> parse(
      List<LinkifyElement> elements, LinkifyOptions options) {
    final list = <LinkifyElement>[];
    for (final element in elements) {
      final text = element.text;
      if (element is! TextElement ||
          !text.contains(':') && !text.contains('：')) {
        list.add(element);
        continue;
      }
      var offset = 0;
      for (final match in _numbers.allMatches(MediaTimestamp.normalize(text))) {
        final clock = match[0]!;
        if (!clock.contains(':')) continue;
        final position = TimestampElement._parse(clock);
        if (position == null) continue;
        if (offset < match.start) {
          list.add(TextElement(text.substring(offset, match.start)));
        }
        list.add(TimestampElement._(
            text.substring(match.start, match.end), position));
        offset = match.end;
      }
      if (offset < text.length) list.add(TextElement(text.substring(offset)));
    }
    return list;
  }
}

class TimestampElement extends LinkableElement {
  final String timestamp;
  final Duration? position;

  // Inline links also accept the legacy single-digit minute in 1:2:03.
  static final _clock = RegExp(r'^\d{1,10}:(?:[0-5]?\d:)?[0-5]\d$');
  static Duration? _parse(String text) =>
      _clock.hasMatch(text) ? MediaTimestamp.fromClock(text) : null;

  TimestampElement(String timestamp)
      : this._(timestamp, _parse(MediaTimestamp.normalize(timestamp)));

  TimestampElement._(this.timestamp, this.position)
      : super(timestamp, timestamp);

  @override
  String toString() {
    return "TimestampElement: '$timestamp' ($text)";
  }

  @override
  bool operator ==(other) => equals(other);

  @override
  int get hashCode => Object.hash(text, originText, url, timestamp);

  @override
  bool equals(other) =>
      other is TimestampElement &&
      super.equals(other) &&
      other.timestamp == timestamp;
}
