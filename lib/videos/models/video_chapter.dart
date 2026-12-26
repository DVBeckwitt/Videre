import 'dart:convert';

import '../../utils/timeline.dart';

/// A named point on the video's playback timeline.
class VideoChapter {
  final String title;
  final Duration start;

  const VideoChapter({required this.title, required this.start});

  static int activeIndexAt(List<VideoChapter> chapters, Duration position) =>
      activeTimelineIndex(chapters, position.inMicroseconds,
          (chapter) => chapter.start.inMicroseconds);

  // Duration stores signed 64-bit microseconds.
  static const _maxStartMilliseconds =
      0x7fffffffffffffff ~/ Duration.microsecondsPerMillisecond;
  static const _time = r'\d{1,10}:[0-5]\d(?::[0-5]\d)?';
  static const _wrapped =
      '(?:\\[$_time\\]|\\($_time\\)|【$_time】|［$_time］|（$_time）)';
  static final _clock = RegExp('^$_time\$');
  static final _clockLabel = RegExp('^(?:$_time|$_wrapped)\$');
  static final _linkLabel =
      RegExp(r'^(?:https?://|www\.)\S+$', caseSensitive: false);
  static final _leading = RegExp('^($_wrapped|$_time' r'(?=\s|[-–—|｜]|:\s))');
  static final _trailing = RegExp('(?:($_wrapped)|([\\s|｜–—])($_time))\$');
  static final _bullet = RegExp(r'^[-*•▪▶]\ufe0f?\s+');
  static final _number =
      RegExp(r'^(?:#(\d{1,3})|\[(\d{1,3})\]|(\d{1,3})(?:[.)、:]| *[-–—|]))\s+');
  static final _separator = RegExp(r'^[-–—|｜:：]\s*');
  static final _endSeparator = RegExp(r'[-–—|｜:：]$');
  static final _heading =
      RegExp(r'^(?:chapters|time ?stamps)\s*[:：]?$', caseSensitive: false);
  static final _reference = RegExp(
      r'(?:\s(?:at|from|until|around|after|before)|\b(?:skip|jump)(?: ahead)? to)$',
      caseSensitive: false);
  static final _named = RegExp(r'[\p{L}\p{N}\p{So}]', unicode: true);
  static final _lineBreaks = RegExp(r'[\u2028\u2029]');
  static final _layoutMarks =
      RegExp(r'[\u200b\u200e\u200f\u202a-\u202e\u2060\u2066-\u2069\ufeff]');
  static final _clockGlyphs = RegExp(r'[٠-٩۰-۹０-９：]');

  // These decimal digit blocks all start at a multiple of 16. Keep a
  // same-length copy for matching so the displayed title stays unchanged.
  static String _asciiClock(String text) => text.replaceAllMapped(
      _clockGlyphs,
      (match) =>
          match[0] == '：' ? ':' : (match[0]!.codeUnitAt(0) % 16).toString());

  /// Optional chapter data on an instance's video details response.
  static List<VideoChapter> parseList(Object? value) {
    if (value is! List) return const [];

    final chapters = <Duration, VideoChapter>{};
    for (final item in value) {
      if (item is! Map) continue;
      final row = item['chapterRenderer'] ??
          item['macroMarkersListItemRenderer'] ??
          item;
      if (row is! Map) continue;
      final title = _text(row['title'] ?? row['name']).trim();
      final start = _structuredStart(row);
      if (!_named.hasMatch(title) || start == null) continue;
      chapters.putIfAbsent(
        start,
        () => VideoChapter(title: title, start: start),
      );
    }
    return chapters.values.toList()..sort((a, b) => a.start.compareTo(b.start));
  }

  static String _text(Object? value) => switch (value) {
        String text => text,
        {'simpleText': String text} => text,
        {'runs': List runs} => [
            for (final run in runs)
              if (run case {'text': String text}) text
          ].join(),
        _ => '',
      };

  static Duration? _structuredStart(Map row) {
    final seconds = row['startTimeSeconds'] ?? row['startSeconds'];
    final millis = row['startTimeMs'] ??
        row['startTimeMillis'] ??
        row['startTimeMilliseconds'] ??
        row['timeRangeStartMillis'] ??
        row['startMs'];
    if (seconds == null && millis == null) {
      // A bare start value without a unit is ambiguous. Accept a clock.
      final clock = _asciiClock(
          _text(row['startTime'] ?? row['start'] ?? row['timeDescription'])
              .trim());
      return _clock.hasMatch(clock) ? _parseClock(clock) : null;
    }
    final number = switch (seconds ?? millis) {
      num value => value.toDouble(),
      String value => double.tryParse(value),
      _ => null,
    };
    if (number == null) return null;
    return _startFromSeconds(
        seconds == null ? number / Duration.millisecondsPerSecond : number);
  }

  static List<Map<String, Object>> writeList(List<VideoChapter> chapters) => [
        for (final chapter in chapters)
          {
            'title': chapter.title,
            'startTimeSeconds':
                chapter.start.inMilliseconds / Duration.millisecondsPerSecond,
          },
      ];

  /// Read a creator's chronological list of timestamped description lines.
  static List<VideoChapter> fromDescription(
    String? description,
    Duration duration,
  ) {
    if (description == null ||
        duration <= Duration.zero ||
        !description.contains(':') && !description.contains('：')) {
      return const [];
    }

    final chapters = <VideoChapter>[];
    var numbered = false;
    var allowBareEnd = true;
    final text = description.replaceAll(_lineBreaks, '\n');
    for (final raw in LineSplitter.split(text)) {
      final line =
          raw.replaceAll(_layoutMarks, '').trim().replaceFirst(_bullet, '');
      if (line.isEmpty) continue;
      if (chapters.isEmpty && _heading.hasMatch(line)) {
        numbered = true;
        continue;
      }
      final row = _descriptionRow(line, allowBareEnd: allowBareEnd);
      if (row == null || row.chapter.start >= duration) {
        allowBareEnd = chapters.isEmpty;
        numbered = false;
        continue;
      }
      final start = row.chapter.start;
      // A creator can omit an unlabelled introduction. Require a heading
      // and consecutive numbered rows before accepting a nonzero first time.
      if (chapters.isEmpty || chapters.first.start > Duration.zero) {
        if (start == Duration.zero) {
          if (chapters.length >= 3) continue;
          chapters.clear();
        } else if (!numbered || row.number != chapters.length + 1) {
          numbered = false;
          continue;
        }
      }
      if (chapters.isNotEmpty && start <= chapters.last.start) continue;
      allowBareEnd = row.titleFirst;
      chapters.add(row.chapter);
    }
    if (chapters.length < 2 ||
        chapters.length == 2 && chapters.first.start > Duration.zero) {
      return const [];
    }
    return chapters;
  }

  static ({VideoChapter chapter, int? number, bool titleFirst})?
      _descriptionRow(String line, {required bool allowBareEnd}) {
    final normalized = _asciiClock(line);
    final index = _number.firstMatch(normalized);
    final offset = index?.end ?? 0;
    final body = normalized.substring(offset);
    final leading = _leading.firstMatch(body);
    final marker = leading ?? _trailing.firstMatch(body);
    if (marker == null) return null;
    final stamp = marker[1] ?? marker[3]!;
    final start = _parseClock(
        _clock.hasMatch(stamp) ? stamp : stamp.substring(1, stamp.length - 1));
    if (start == null) return null;
    final label = leading != null
        ? line.substring(offset + marker.end).trimLeft()
        : line.substring(offset, offset + marker.start).trimRight();
    final title = label
        .replaceFirst(leading != null ? _separator : _endSeparator, '')
        .trim();
    // A second clock or a bare URL gives the chapter no name.
    if (!_named.hasMatch(title) ||
        _clockLabel.hasMatch(_asciiClock(title)) ||
        _linkLabel.hasMatch(title)) {
      return null;
    }
    // A plain time at the end of prose isn't a chapter in a time-first
    // list. Accept bare trailing times only in a title-first index.
    if (leading == null &&
        index == null &&
        (_reference.hasMatch(title) ||
            title == label &&
                !allowBareEnd &&
                marker[2]?.trim().isEmpty == true)) {
      return null;
    }
    return (
      chapter: VideoChapter(title: title, start: start),
      number:
          index == null ? null : int.parse(index[1] ?? index[2] ?? index[3]!),
      titleFirst: leading == null,
    );
  }

  // Only called for a validated clock. The leading field has at most
  // ten digits, so both minutes and hours fit while converting to seconds.
  static Duration? _parseClock(String timestamp) {
    final seconds = timestamp.split(':').fold(0,
        (total, part) => total * Duration.secondsPerMinute + int.parse(part));
    return _startFromSeconds(seconds.toDouble());
  }

  static Duration? _startFromSeconds(double? seconds) {
    if (seconds == null || !seconds.isFinite || seconds.isNegative) return null;
    final milliseconds = seconds * Duration.millisecondsPerSecond;
    if (milliseconds > _maxStartMilliseconds) return null;
    return Duration(milliseconds: milliseconds.round());
  }
}
