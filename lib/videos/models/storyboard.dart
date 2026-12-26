import 'dart:math' as math;

/// Invidious's storyboard interval is in milliseconds; dimensions describe a
/// single frame, while storyboardWidth/Height count columns and rows.
class Storyboard {
  final String templateUrl;
  final int width, height, count, interval, columns, rows, sheets;

  const Storyboard({
    required this.templateUrl,
    required this.width,
    required this.height,
    required this.count,
    required this.interval,
    required this.columns,
    required this.rows,
    required this.sheets,
  });

  factory Storyboard.fromJson(Map<String, dynamic> json) {
    final board = Storyboard(
      templateUrl: json['templateUrl'] as String,
      width: json['width'] as int,
      height: json['height'] as int,
      count: json['count'] as int,
      interval: json['interval'] as int,
      columns: json['storyboardWidth'] as int,
      rows: json['storyboardHeight'] as int,
      sheets: json['storyboardCount'] as int,
    );
    final uri = Uri.tryParse(board.templateUrl);
    if (uri == null ||
        board.templateUrl.isEmpty ||
        (uri.hasScheme && uri.scheme != 'https' && uri.scheme != 'http') ||
        board.width <= 0 ||
        board.height <= 0 ||
        board.columns <= 0 ||
        board.rows <= 0 ||
        board.count <= 0 ||
        board.sheets <= 0 ||
        board.interval < 0 ||
        board.columns > 8192 ~/ board.width ||
        board.rows > 8192 ~/ board.height ||
        board.width * board.height * board.columns * board.rows > 16777216) {
      throw const FormatException('Invalid storyboard');
    }
    return board;
  }

  static List<Storyboard> parseList(Object? value) {
    if (value is! List) return const [];
    final result = <Storyboard>[];
    for (final entry in value) {
      if (entry is! Map) continue;
      try {
        result.add(Storyboard.fromJson(Map<String, dynamic>.from(entry)));
      } catch (_) {
        // Optional preview metadata must never prevent video playback.
      }
    }
    return result;
  }

  Map<String, dynamic> toJson() => {
        'templateUrl': templateUrl,
        'width': width,
        'height': height,
        'count': count,
        'interval': interval,
        'storyboardWidth': columns,
        'storyboardHeight': rows,
        'storyboardCount': sheets,
      };

  static List<Storyboard> preferredLevels(
      Iterable<Storyboard> boards, double targetWidth,
      {double maxHeight = double.infinity}) {
    final width = math.max(1.0, targetWidth);
    double scale(Storyboard board) =>
        math.max(board.width / width, board.height / maxHeight);
    return boards.toList()
      ..sort((a, b) {
        final x = scale(a), y = scale(b);
        if ((x >= 1) != (y >= 1)) return x >= 1 ? -1 : 1;
        return x >= 1 ? x.compareTo(y) : y.compareTo(x);
      });
  }

  static Storyboard? select(List<Storyboard> boards, double targetWidth) =>
      preferredLevels(boards, targetWidth).firstOrNull;

  int _frameCount(Duration duration) {
    final perSheet = columns * rows;
    // Cap before multiplying: malformed counts must not overflow the limit.
    var frames = sheets > count ~/ perSheet ? count : perSheet * sheets;
    final length = duration.inMicroseconds;
    if (length > 0 && interval > 0) {
      final playableFrames =
          (length - 1) ~/ Duration.microsecondsPerMillisecond ~/ interval + 1;
      if (playableFrames < frames) frames = playableFrames;
    }
    return frames;
  }

  /// The tile covering this time. A partial level cannot supply later frames.
  int? indexAt(Duration position, Duration duration, {bool nearest = false}) {
    final length = duration.inMicroseconds;
    if (interval == 0 && length <= 0) return null;
    if (position <= Duration.zero) return 0;
    final time = length > 0 && position.inMicroseconds >= length
        ? length - 1
        : position.inMicroseconds;
    final int index;
    if (interval > 0) {
      index = time ~/ Duration.microsecondsPerMillisecond ~/ interval;
    } else {
      // An older overview spans the entire duration, including the fractional
      // remainder between frames. Avoid overflow on malformed, huge counts.
      index = time <= 0x1fffffffffffff ~/ count
          ? time * count ~/ length
          : (BigInt.from(time) * BigInt.from(count) ~/ BigInt.from(length))
              .toInt();
    }
    final frames = _frameCount(duration);
    return index < frames
        ? index
        : nearest
            ? frames - 1
            : null;
  }

  static final _sheetPlaceholder = RegExp(r'\$M|%24M', caseSensitive: false);

  StoryboardFrame? frameAt(Duration position, Duration duration,
      {int offset = 0}) {
    final center = indexAt(position, duration, nearest: true);
    if (center == null) return null;
    // Resolve neighbors from the clamped center without repeating edge frames.
    if (offset < -center || offset >= _frameCount(duration) - center) {
      return null;
    }
    final index = center + offset;
    final perSheet = columns * rows;
    final sheet = index ~/ perSheet;
    final url = templateUrl.replaceAll(_sheetPlaceholder, '$sheet');
    if (sheet > 0 && url == templateUrl) return null;
    return StoryboardFrame(
        this, url, index % columns, (index % perSheet) ~/ columns);
  }
}

class StoryboardFrame {
  final Storyboard storyboard;
  final String url;
  final int column, row;

  const StoryboardFrame(this.storyboard, this.url, this.column, this.row);
}
