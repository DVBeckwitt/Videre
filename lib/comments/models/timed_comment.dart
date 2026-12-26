import 'package:clipious/network/content_link.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/timeline.dart';

import 'comment.dart';

typedef _ParsedTime = ({String text, Duration? time});

/// Keeps timestamp hits and misses for just the last batch of loaded comments.
/// Pages append in order, but the comments and their IDs are mutable.
class TimedCommentCache {
  (String, Duration, String?)? _scope;
  List<_ParsedTime?> _times = const [];

  List<_ParsedTime?>? _begin(String videoId, Duration duration, String? url) {
    final scope = (videoId, duration, url);
    final previous = _scope == scope ? _times : null;
    _scope = scope;
    _times = [];
    return previous;
  }
}

/// A loaded comment anchored to its earliest valid point in the video.
class TimedComment {
  const TimedComment._(this.comment, this.timestamp);

  final Comment comment;
  final Duration timestamp;

  // Refuse partial matches in malformed tokens like 1:02:99 and -0:30.
  static final _clock = RegExp(
    r'(?<![\w.:/@+=-])(\d+):([0-5]\d)(?::([0-5]\d))?(?![\w/]|\.\d|:[^\s]|:$)',
  );

  static final _linkTime = RegExp(
    r'^(?:\d+|(?=\d)(?:\d+h)?(?:\d+m)?(?:\d+s)?)$',
  );

  static List<TimedComment> index(
    Iterable<Comment> comments, {
    required String videoId,
    required Duration duration,
    Server? server,
    TimedCommentCache? cache,
  }) {
    final previous = cache?._begin(videoId, duration, server?.url);
    if (duration <= Duration.zero) return const [];

    final seen = <String>{};
    final indexed = <({TimedComment entry, int order})>[];
    for (final (order, comment) in comments.indexed) {
      final id = comment.commentId.trim();
      if (seen.contains(id)) {
        // Keep positions aligned without caching a miss for an unparsed row.
        cache?._times.add(null);
        continue;
      }

      final text = comment.content;
      final prior = previous?.elementAtOrNull(order);
      final parsed = prior != null && prior.text == text
          ? prior
          : (text: text, time: _earliest(text, videoId, duration, server));
      cache?._times.add(parsed);
      final earliest = parsed.time;
      if (earliest == null) continue;
      if (id.isNotEmpty) seen.add(id);
      indexed.add((entry: TimedComment._(comment, earliest), order: order));
    }
    indexed.sort((a, b) {
      final time = a.entry.timestamp.compareTo(b.entry.timestamp);
      return time == 0 ? a.order.compareTo(b.order) : time;
    });
    return List<TimedComment>.unmodifiable(indexed.map((row) => row.entry));
  }

  static Duration? _earliest(
    String text,
    String videoId,
    Duration duration,
    Server? server,
  ) {
    Duration? earliest;
    for (final timestamp in _timestampsIn(text, videoId, duration, server)) {
      if (timestamp < duration && (earliest == null || timestamp < earliest)) {
        earliest = timestamp;
      }
    }
    return earliest;
  }

  /// Index of the last comment at or before [position], or -1 before the first.
  static int activeIndexAt(List<TimedComment> index, Duration position) =>
      activeTimelineIndex(index, position.inMicroseconds,
          (item) => item.timestamp.inMicroseconds);

  static Iterable<Duration> _timestampsIn(
    String text,
    String videoId,
    Duration duration,
    Server? server,
  ) sync* {
    var start = 0;
    for (final address in ContentLink.webAddressesIn(text)) {
      yield* _clockTimes(text.substring(start, address.start), duration);
      final link = ContentLink.parse(address.uri, server: server);
      final timestamp = link?.timestamp;
      if (link != null &&
          link.kind == ContentLinkKind.video &&
          link.id == videoId &&
          timestamp != null &&
          _linkTime.hasMatch(timestamp)) {
        yield link.startAt!;
      }
      start = address.end;
    }
    yield* _clockTimes(text.substring(start), duration);
  }

  static Iterable<Duration> _clockTimes(String text, Duration duration) sync* {
    for (final match in _clock.allMatches(text)) {
      final first = int.tryParse(match[1]!);
      final last = match[3];
      final unit =
          last == null ? Duration.secondsPerMinute : Duration.secondsPerHour;
      final remaining = last == null
          ? int.parse(match[2]!)
          : int.parse(match[2]!) * Duration.secondsPerMinute + int.parse(last);
      final maxSeconds = duration.inSeconds;
      // Bound the multiplication before constructing the Duration.
      if (first == null ||
          maxSeconds < remaining ||
          first > (maxSeconds - remaining) ~/ unit) {
        continue;
      }
      yield Duration(seconds: first * unit + remaining);
    }
  }
}
