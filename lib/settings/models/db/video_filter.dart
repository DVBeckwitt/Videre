import 'package:clipious/videos/models/video.dart';
import 'package:copy_with_extension/copy_with_extension.dart';
import 'package:flutter/cupertino.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/utils.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:logging/logging.dart';

part 'video_filter.g.dart';

final log = Logger('Video Filter DB');

const defaultStartTime = "00:00:00";
const defaultEndTime = "23:59:59";
const wholeWeek = [1, 2, 3, 4, 5, 6, 7];

enum FilterType {
  title,
  channelName,
  length;

  static String localizedType(FilterType? type, AppLocalizations locals) {
    if (type == null) {
      return '';
    }
    switch (type) {
      case FilterType.channelName:
        return locals.videoFilterTypeChannelName;
      case FilterType.length:
        return locals.videoFilterTypeVideoLength;
      case FilterType.title:
        return locals.videoFilterTypeVideoTitle;
    }
  }
}

enum FilterOperation {
  contain,
  notContain,
  lowerThan,
  higherThan;

  static String localizedLabel(FilterOperation? op, AppLocalizations locals) {
    if (op == null) {
      return "";
    }
    switch (op) {
      case FilterOperation.contain:
        return locals.videoFilterOperationContains;
      case FilterOperation.notContain:
        return locals.videoFilterOperationNotContain;
      case FilterOperation.lowerThan:
        return locals.videoFilterOperationLowerThan;
      case FilterOperation.higherThan:
        return locals.videoFilterOperationHigherThan;
    }
  }
}

@JsonSerializable()
@CopyWith(constructor: "_")
class VideoFilter {
  // will be the key on sembast, we don't need to store it as data
  @JsonKey(includeFromJson: false, includeToJson: false)
  String uuid = '';

  String? channelId;

  FilterOperation? operation = FilterOperation.contain;
  FilterType? type = FilterType.title;

  String? value;

  bool filterAll = false;
  bool hideFromFeed = false;

  VideoFilter._(
      this.uuid,
      this.channelId,
      this.operation,
      this.type,
      this.value,
      this.filterAll,
      this.hideFromFeed,
      this.daysOfWeek,
      this.startTime,
      this.endTime);

  VideoFilter({required this.value, this.channelId});

  String? get dbType {
    return type?.name ?? '';
  }

  List<int> daysOfWeek = wholeWeek;
  String startTime = defaultStartTime;
  String endTime = defaultEndTime;

  factory VideoFilter.fromJson(Map<String, dynamic> json) =>
      _$VideoFilterFromJson(json);

  Map<String, dynamic> toJson() => _$VideoFilterToJson(this);

  set dbType(String? value) {
    type =
        FilterType.values.where((element) => element.name == value).firstOrNull;
  }

  String? get dbOperation {
    return operation?.name ?? '';
  }

  set dbOperation(String? value) {
    operation = FilterOperation.values
        .where((element) => element.name == value)
        .firstOrNull;
  }

  static Video _innerFilterVideo(Video v, List<VideoFilter> filters) {
    var matches = filters.where((element) => element.filterVideo(v)).toList();
    final filterHide = matches.any((element) => element.hideFromFeed);

    return v.copyWith(
        matchedFilters: matches,
        filtered: matches.isNotEmpty,
        filterHide: filterHide);
  }

  /// Keep every row for pagination. A masked or hidden row still occupies
  /// its original position in the server's result page.
  static Future<List<Video>> filterVideos(List<Video>? videos) async {
    if (videos == null || videos.isEmpty) return [];
    final filters = db.getAllFilters();
    return videos.map((video) => _innerFilterVideo(video, filters)).toList();
  }

  static String _channelId(String id) =>
      id.startsWith('/channel/') ? id.substring(9) : id;

  bool filterVideo(Video video) {
    final channel = channelId;
    if (channel != null) {
      if (_channelId(channel) != _channelId(video.authorId ?? '')) return false;
      if (filterAll) return !isTimeAllowed();
    }
    final matches = switch (type) {
      FilterType.title => _matchesText(video.title ?? ''),
      FilterType.channelName => _matchesText(video.author),
      FilterType.length => _matchesLength(video.lengthSeconds),
      null => false,
    };
    return matches && !isTimeAllowed();
  }

  // A filter can be edited in place. Reuse its expression only while the
  // source text matches, including a failed parse of an older saved rule.
  String? _source;
  RegExp? _compiled;

  RegExp? get _pattern {
    final source = value ?? '';
    if (_source != source) {
      _source = source;
      try {
        _compiled = RegExp(source, caseSensitive: false);
      } on FormatException {
        _compiled = null;
      }
    }
    return _compiled;
  }

  bool get hasValidValue => type == FilterType.length
      ? int.tryParse(value ?? '0') != null
      : _pattern != null;

  bool _matchesText(String? text) {
    final pattern = _pattern;
    if (pattern == null) return false;
    if (text == null) return true;
    return switch (operation) {
      FilterOperation.contain => pattern.hasMatch(text),
      FilterOperation.notContain => !pattern.hasMatch(text),
      _ => false,
    };
  }

  bool _matchesLength(int? seconds) {
    if (seconds == null) return false;
    final limit = int.tryParse(value ?? '0');
    if (limit == null) return false;
    return switch (operation) {
      FilterOperation.higherThan => seconds > limit,
      FilterOperation.lowerThan => seconds < limit,
      _ => false,
    };
  }

  static final _clock = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d$');
  static bool isClockTime(String time) => _clock.hasMatch(time);

  static int? _seconds(String time, String fallback, int seconds) {
    if (time.isEmpty || time == fallback) return seconds;
    if (!isClockTime(time)) return null;
    return int.parse(time.substring(0, 2)) * 3600 +
        int.parse(time.substring(3, 5)) * 60 +
        int.parse(time.substring(6));
  }

  /// Outside the filter's scheduled days or inclusive local time range.
  bool isTimeAllowed([DateTime? at]) {
    final start = _seconds(startTime, defaultStartTime, 0);
    final end = _seconds(endTime, defaultEndTime, 86399);
    if (start == null || end == null) return true;
    final now = at ?? DateTime.now();
    if (daysOfWeek.isNotEmpty && !daysOfWeek.contains(now.weekday)) return true;
    final second = now.hour * 3600 + now.minute * 60 + now.second;
    return second < start || second > end;
  }

  String localizedLabel(AppLocalizations locals, BuildContext context) {
    String str = "";
    if (filterAll) {
      str = locals.videoFilterWholeChannel(hideFromFeed
          ? locals.videoFilterHideLabel
          : locals.videoFilterFilterLabel);
    } else if (type != null && operation != null) {
      log.fine("Filter type $hideFromFeed");
      str = locals.videoFilterDescriptionString(
          hideFromFeed
              ? locals.videoFilterHideLabel
              : locals.videoFilterFilterLabel,
          FilterType.localizedType(type!, locals).toLowerCase(),
          FilterOperation.localizedLabel(operation!, locals).toLowerCase(),
          value ?? '');
    }

    String daysOfWeek = localizedDaysOfWeek(locals);
    if (daysOfWeek.isNotEmpty) {
      if (str.isNotEmpty) {
        str += "\n$daysOfWeek";
      } else {
        str = daysOfWeek;
      }
    }

    String localizedTime = localizedTimes(locals, context);
    if (localizedTime.isNotEmpty) {
      if (str.isNotEmpty) {
        str += "\n$localizedTime";
      } else {
        str = localizedTime;
      }
    }

    return str;
  }

  String localizedDaysOfWeek(AppLocalizations locals) {
    if (daysOfWeek.isNotEmpty && daysOfWeek.length != 7) {
      final ordered = daysOfWeek.toList()..sort();
      return locals.videoFilterAppliedOn(
          ordered.map((e) => getWeekdayName(e)).join(", "));
    } else {
      return '';
    }
  }

  String localizedTimes(AppLocalizations locals, BuildContext context) {
    String str = '';
    if (startTime != defaultStartTime || endTime != defaultEndTime) {
      final from = startTime.isEmpty ? defaultStartTime : startTime;
      final to = endTime.isEmpty ? defaultEndTime : endTime;
      if (!isClockTime(from) || !isClockTime(to)) return locals.error;
      final start = timeStringToTimeOfDay(from);
      final end = timeStringToTimeOfDay(to);
      str = locals.videoFilterTimeOfDayFromTo(
          start.format(context), end.format(context));
    }

    return str;
  }
}
