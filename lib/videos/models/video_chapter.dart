import 'dart:convert';

import '../../utils/models/media_timestamp.dart';
import '../../utils/timeline.dart';

/// A named point on the video's playback timeline.
class VideoChapter {
  final String title;
  final Duration start;

  const VideoChapter({required this.title, required this.start});

  @override
  bool operator ==(Object other) =>
      other is VideoChapter && title == other.title && start == other.start;

  @override
  int get hashCode => Object.hash(title, start);

  static int activeIndexAt(List<VideoChapter> chapters, Duration position) =>
      activeTimelineIndex(chapters, position.inMicroseconds,
          (chapter) => chapter.start.inMicroseconds);

  static const _time = MediaTimestamp.pattern;
  static const _wrapped = MediaTimestamp.wrappedPattern;
  static final _clock = MediaTimestamp.plainClock;
  static final _clockLabel = MediaTimestamp.clockLabel;
  static final _linkLabel =
      RegExp(r'^(?:https?://|www\.)\S+$', caseSensitive: false);
  static final _trailing = RegExp('(?:($_wrapped)|([\\s|｜–—])($_time))\$');
  static final _bullet = RegExp(r'^[-*•▪▶]\ufe0f?\s+');
  static final _number =
      RegExp(r'^(?:#(\d{1,3})|\[(\d{1,3})\]|(\d{1,3})(?:[.)、:]| *[-–—|]))\s+');
  static final _endSeparator = RegExp(r'[-–—|｜:：]$');
  static final _heading =
      RegExp(r'^(?:chapters|time ?stamps)\s*[:：]?$', caseSensitive: false);
  static final _reference = RegExp(
      r'(?:\s(?:at|from|until|around|after|before)|\b(?:skip|jump)(?: ahead)? to)$',
      caseSensitive: false);
  static final _named = RegExp(r'[\p{L}\p{N}\p{So}]', unicode: true);
  static final _lineBreaks = RegExp(r'[\u2028\u2029]');

  static bool _hasTitle(String title) =>
      _named.hasMatch(title) &&
      !_clockLabel.hasMatch(MediaTimestamp.normalize(title)) &&
      !_linkLabel.hasMatch(title);

  /// Optional chapter data on an instance's video details response.
  static List<VideoChapter> parseList(Object? value) =>
      value is List ? _parseRows(value, saved: false) : const [];

  /// Preserve existing labels when a download has no alternative chapter source.
  static List<VideoChapter>? parseSavedList(Object? value) =>
      value is List ? _parseRows(value, saved: true) : null;

  static List<VideoChapter> _parseRows(List<Object?> rows,
      {required bool saved}) {
    final chapters = <Duration, VideoChapter>{};
    for (final item in rows) {
      if (item is! Map) continue;
      final row = item['chapterRenderer'] ??
          item['macroMarkersListItemRenderer'] ??
          item;
      if (row is! Map) continue;
      final title = _text(row['title'] ?? row['name']).trim();
      final validTitle = saved
          ? _named.hasMatch(title)
          : _hasTitle(MediaTimestamp.stripLayout(title));
      if (!validTitle) continue;
      final start = _structuredStart(row);
      if (start == null) continue;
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
      final text =
          _text(row['startTime'] ?? row['start'] ?? row['timeDescription']);
      final clock = MediaTimestamp.normalize(MediaTimestamp.stripLayout(text));
      return _clock.hasMatch(clock) ? MediaTimestamp.fromClock(clock) : null;
    }
    final number = switch (seconds ?? millis) {
      num value => value.toDouble(),
      String value => double.tryParse(value),
      _ => null,
    };
    if (number == null) return null;
    return MediaTimestamp.fromSeconds(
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
      final line = MediaTimestamp.stripLayout(raw).replaceFirst(_bullet, '');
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
    final normalized = MediaTimestamp.normalize(line);
    final index = _number.firstMatch(normalized);
    final offset = index?.end ?? 0;
    final body = normalized.substring(offset);
    final leading = MediaTimestamp.leadingLabelClock.firstMatch(body);
    final marker = leading ?? _trailing.firstMatch(body);
    if (marker == null) return null;
    final stamp = marker[1] ?? marker[3]!;
    final start = MediaTimestamp.fromClock(
        _clock.hasMatch(stamp) ? stamp : stamp.substring(1, stamp.length - 1));
    if (start == null) return null;
    final label = leading != null
        ? line.substring(offset + marker.end).trimLeft()
        : line.substring(offset, offset + marker.start).trimRight();
    final title =
        (leading != null ? label : label.replaceFirst(_endSeparator, ''))
            .trim();
    if (!_hasTitle(title)) return null;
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
}
