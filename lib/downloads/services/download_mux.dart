import 'dart:async';
import 'dart:io';

import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:dio/dio.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/media_information.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;

import 'download_space.dart';
import '../../utils/app_storage.dart';
import 'linux_media_tools.dart';

/// Encode chapter ranges for FFmpeg's metadata demuxer.
String videoChapterMetadata(List<VideoChapter> chapters, Duration duration) {
  final durationMs = duration.inMilliseconds;
  final titlesByStart = <int, String>{};
  for (final chapter in chapters) {
    final start = chapter.start.inMilliseconds;
    if (chapter.start.isNegative || start >= durationMs) continue;
    final title = chapter.title
        .replaceAll('\x00', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .trim();
    if (title.isNotEmpty) titlesByStart.putIfAbsent(start, () => title);
  }
  if (titlesByStart.isEmpty) return '';

  final starts = titlesByStart.keys.toList()..sort();
  final metadata = StringBuffer(';FFMETADATA1\n');
  final specialCharacters = RegExp(r'[=;#\\\n]');
  for (var i = 0; i < starts.length; i++) {
    final start = starts[i];
    final end = i + 1 == starts.length ? durationMs : starts[i + 1];
    final title = titlesByStart[start]!
        .replaceAllMapped(specialCharacters, (match) => '\\${match[0]}');
    metadata
      ..writeln('[CHAPTER]')
      ..writeln('TIMEBASE=1/1000')
      ..writeln('START=$start')
      ..writeln('END=$end')
      ..writeln('title=$title');
  }
  return metadata.toString();
}

List<String> videoDownloadMuxArguments({
  required String videoPath,
  required String audioPath,
  required String output,
  required DownloadContainer container,
  Caption? caption,
  String? captionPath,
  String? chapterPath,
}) {
  assert((caption == null) == (captionPath == null));
  return [
    '-y',
    '-i',
    videoPath,
    '-i',
    audioPath,
    if (caption != null) ...['-i', captionPath!],
    if (chapterPath != null) ...['-f', 'ffmetadata', '-i', chapterPath],
    if (caption != null || chapterPath != null) ...[
      '-map',
      '0:v:0',
      '-map',
      '1:a:0',
    ],
    if (caption != null) ...[
      '-map',
      '2:s:0',
      '-c:s',
      container == DownloadContainer.mp4 ? 'mov_text' : 'webvtt',
      '-metadata:s:s:0',
      'title=${caption.label}',
      if (caption.languageCode != null) ...[
        '-metadata:s:s:0',
        'language=${caption.languageCode}',
      ],
    ],
    if (chapterPath != null) ...['-map_chapters', caption == null ? '2' : '3'],
    '-c:v',
    'copy',
    '-c:a',
    'copy',
    output,
  ];
}

String _inputDemuxer(DownloadedVideo video, MusicDownloadFormat? inputFormat) =>
    switch (inputFormat) {
      MusicDownloadFormat.mp3 => 'mp3',
      MusicDownloadFormat.opus => 'ogg',
      MusicDownloadFormat.m4a => 'mov',
      null => video.container == DownloadContainer.mp4 ? 'mov' : 'matroska',
    };

typedef _AudioRange = ({int start, int end});

// Watch audio keeps its selected stream container. Music uses the format the
// user chose for the library, which can differ from the downloaded stream.
MusicDownloadFormat _editedAudioFormat(DownloadedVideo video) =>
    video.musicFormat ??
    (video.container == DownloadContainer.mp4
        ? MusicDownloadFormat.m4a
        : MusicDownloadFormat.opus);

class NoSponsorAudioSegments implements Exception {
  const NoSponsorAudioSegments();
}

class DownloadSponsorEditFailed implements Exception {
  const DownloadSponsorEditFailed();
}

/// Retained spans on the actual local audio timeline, in microseconds.
class SponsorAudioEdit {
  static const _maxSegments = 128;
  final List<_AudioRange> _keep;
  final Duration duration;

  SponsorAudioEdit._(this._keep, this.duration);

  factory SponsorAudioEdit({
    required Duration sourceDuration,
    required Iterable<SponsorSegment> segments,
    required Set<SponsorSegmentType> categories,
  }) {
    final end = sourceDuration.inMicroseconds;
    if (end <= 0) throw const FormatException('Invalid audio duration');
    int boundary(double seconds) =>
        (seconds.clamp(0, end / Duration.microsecondsPerSecond) *
                Duration.microsecondsPerSecond)
            .round();
    final cuts = <_AudioRange>[];
    for (final segment in segments) {
      final times = segment.segment;
      if (segment.actionType != 'skip' ||
          !categories.contains(segment.category) ||
          times.length != 2 ||
          !times.every((time) => time.isFinite)) {
        continue;
      }
      final start = boundary(times.first);
      final finish = boundary(times.last);
      if (finish > start) cuts.add((start: start, end: finish));
      if (cuts.length > _maxSegments) {
        throw const FormatException('Too many saved audio segments');
      }
    }
    if (cuts.isEmpty) throw const NoSponsorAudioSegments();
    cuts.sort((a, b) => a.start.compareTo(b.start));
    final keep = <_AudioRange>[];
    var cursor = 0;
    for (final cut in cuts) {
      if (cut.start > cursor) keep.add((start: cursor, end: cut.start));
      if (cut.end > cursor) cursor = cut.end;
    }
    if (cursor < end) keep.add((start: cursor, end: end));
    if (keep.isEmpty) {
      throw const FormatException(
          'Saved segments would remove the entire song');
    }
    return SponsorAudioEdit._(
        keep,
        Duration(
            microseconds:
                keep.fold(0, (sum, span) => sum + span.end - span.start)));
  }

  String get timingSignature =>
      _keep.map((span) => '${span.start}-${span.end}').join(',');

  String get _filter {
    String seconds(int time) =>
        (time / Duration.microsecondsPerSecond).toStringAsFixed(6);
    final count = _keep.length;
    final graph = <String>[
      if (count > 1)
        '[0:a:0]asetpts=PTS-STARTPTS,asplit=$count'
            '${List.generate(count, (index) => '[part$index]').join()}',
      for (var index = 0; index < count; index++)
        '${count == 1 ? '[0:a:0]asetpts=PTS-STARTPTS,' : '[part$index]'}'
            'atrim=start=${seconds(_keep[index].start)}:end=${seconds(_keep[index].end)},'
            'asetpts=PTS-STARTPTS[${count == 1 ? 'edited' : 'keep$index'}]',
      if (count > 1)
        '${List.generate(count, (index) => '[keep$index]').join()}'
            'concat=n=$count:v=0:a=1[edited]',
    ];
    return graph.join(';');
  }

  bool matchesOutput(AudioExportInfo info, MusicDownloadFormat format) {
    final codec = switch (format) {
      MusicDownloadFormat.mp3 => 'mp3',
      MusicDownloadFormat.opus => 'opus',
      MusicDownloadFormat.m4a => 'aac',
    };
    // Container durations include encoder delay and padding.
    return info.streamCount == 1 &&
        info.codec == codec &&
        info.duration > Duration.zero &&
        (info.duration - duration).abs() <= const Duration(milliseconds: 150);
  }

  bool matchesDownloadOutput(AudioExportInfo info, DownloadedVideo video) =>
      matchesOutput(info, _editedAudioFormat(video));
}

typedef AudioExportInfo = ({Duration duration, String codec, int streamCount});
typedef AudioExportProbe = Future<AudioExportInfo> Function(
    String input, DownloadedVideo audio, CancelToken token);

Future<double?> _scanAudioDuration(
    String input, String demuxer, CancelToken token) async {
  // Streaming WebM can omit both durations. Measure the selected audio on the
  // same zero-based timeline as the edit, without keeping decoded audio.
  final temporary = await Directory.systemTemp.createTemp('videre-audio-time-');
  final progress = File(path.join(temporary.path, 'progress'));
  try {
    await runDownloadMux([
      '-v',
      'error',
      '-stats_period',
      '3600',
      '-progress',
      progress.path,
      '-protocol_whitelist',
      'file',
      '-f',
      demuxer,
      '-i',
      input,
      '-map',
      '0:a:0',
      '-af',
      'asetpts=PTS-STARTPTS',
      '-f',
      'null',
      '-'
    ], token);
    final lines = await progress.readAsLines();
    if (lines.lastOrNull != 'progress=end') return null;
    const field = 'out_time_us=';
    final time =
        lines.reversed.where((line) => line.startsWith(field)).firstOrNull;
    final micros =
        time == null ? null : int.tryParse(time.substring(field.length));
    return micros == null ? null : micros / Duration.microsecondsPerSecond;
  } finally {
    await temporary.delete(recursive: true);
  }
}

Future<AudioExportInfo> probeAudioExport(
    String input, DownloadedVideo audio, CancelToken token) async {
  if (token.isCancelled) throw token.cancelError!;
  if (await File(input).length() <= 0) {
    throw const FormatException('Empty audio export file');
  }
  final demuxer = _inputDemuxer(audio, audio.musicFormat);
  final MediaInformation? parsed;
  if (usesLinuxStorage) {
    parsed = await probeLinuxMedia(input, token, demuxer: demuxer);
  } else {
    final session = await FFprobeKit.getMediaInformationFromCommandArguments([
      '-v',
      'error',
      '-of',
      'json',
      '-show_format',
      '-show_streams',
      '-protocol_whitelist',
      'file',
      '-f',
      demuxer,
      '-i',
      input,
    ]);
    if (token.isCancelled) throw token.cancelError!;
    parsed = (await session.getReturnCode())?.isValueSuccess() == true
        ? session.getMediaInformation()
        : null;
  }
  final streams = parsed?.getStreams() ?? const [];
  final track =
      streams.where((stream) => stream.getType() == 'audio').firstOrNull;
  final codec = track?.getCodec();
  if (codec == null || codec.isEmpty) {
    throw const FormatException('Could not verify the local audio file');
  }
  // A progressive MP4 can contain a longer video track. The container's
  // duration then overstates how much audio can be retained after cutting.
  var duration = double.tryParse(track?.getStringProperty('duration') ?? '');
  if ((duration == null || duration == 0) && streams.length == 1) {
    duration = double.tryParse(parsed?.getDuration() ?? '');
  }
  if (duration == null || duration == 0) {
    duration = await _scanAudioDuration(input, demuxer, token);
  }
  if (duration == null ||
      !duration.isFinite ||
      duration <= 0 ||
      duration > const Duration(days: 7).inSeconds) {
    throw const FormatException('Could not verify the local audio file');
  }
  return (
    duration: Duration(
        microseconds: (duration * Duration.microsecondsPerSecond).round()),
    codec: codec,
    streamCount: streams.length,
  );
}

/// Preserves audio packets at highest quality when the codecs already match.
List<String> musicMuxArguments({
  required String input,
  required String output,
  required DownloadedVideo video,
  MusicDownloadFormat? inputFormat,
  String? sourceCodec,
  SponsorAudioEdit? edit,
}) {
  if (path.equals(input, output)) {
    throw ArgumentError('Music export needs a separate output file');
  }
  final demuxer = _inputDemuxer(video, inputFormat);
  final format = edit == null
      ? video.musicFormat ?? MusicDownloadFormat.mp3
      : _editedAudioFormat(video);
  final plainWebm = edit != null &&
      video.musicFormat == null &&
      format == MusicDownloadFormat.opus;
  final codec = sourceCodec?.trim().toLowerCase() ??
      switch (demuxer) {
        'mp3' => 'mp3',
        'ogg' => 'opus',
        'mov' => 'aac',
        _ => null,
      };
  final target = video.musicPolicy?.quality.targetBitrate;
  final options = switch ((format, target)) {
    (MusicDownloadFormat.mp3, final int rate) => [
        'libmp3lame',
        '-b:a',
        '$rate'
      ],
    (MusicDownloadFormat.opus, final int rate) => [
        'libopus',
        '-b:a',
        '$rate',
        '-vbr',
        'on'
      ],
    (MusicDownloadFormat.m4a, final int rate) => ['aac', '-b:a', '$rate'],
    (MusicDownloadFormat.mp3, null) when edit == null && codec == 'mp3' => [
        'copy'
      ],
    (MusicDownloadFormat.mp3, null) => ['libmp3lame', '-q:a', '0'],
    (MusicDownloadFormat.opus, null) when edit == null && codec == 'opus' => [
        'copy'
      ],
    (MusicDownloadFormat.opus, null) => [
        'libopus',
        '-b:a',
        '256k',
        '-vbr',
        'on'
      ],
    (MusicDownloadFormat.m4a, null)
        when edit == null &&
            (codec == 'aac' || (codec?.startsWith('mp4a') ?? false)) =>
      ['copy'],
    (MusicDownloadFormat.m4a, null) => ['aac', '-b:a', '320k'],
  };
  final metadata = video.musicMetadata;
  String usable(String? value) => value?.replaceAll('\x00', '').trim() ?? '';
  final title = usable(metadata?.title);
  final artist = usable(metadata?.artist);
  final tags = {
    'title': title.isEmpty ? usable(video.title) : title,
    'artist': artist.isEmpty ? usable(video.author) : artist,
    'album': usable(metadata?.album),
  };
  return [
    '-y',
    '-protocol_whitelist',
    'file',
    '-f',
    demuxer,
    '-i',
    input,
    if (edit != null) ...['-filter_complex', edit._filter],
    '-map',
    edit == null ? '0:a:0' : '[edited]',
    '-c:a',
    ...options,
    '-map_metadata',
    '-1',
    '-map_metadata:s',
    '-1',
    '-map_chapters',
    '-1',
    for (final tag in tags.entries)
      if (tag.value.isNotEmpty) ...['-metadata', '${tag.key}=${tag.value}'],
    '-f',
    switch (format) {
      MusicDownloadFormat.mp3 => 'mp3',
      MusicDownloadFormat.opus => plainWebm ? 'webm' : 'opus',
      MusicDownloadFormat.m4a => 'ipod',
    },
    output,
  ];
}

/// Legacy WebM downloads may contain Opus or Vorbis without a recorded codec.
Future<void> runMusicDownloadMux({
  required String input,
  required String output,
  required DownloadedVideo video,
  required CancelToken token,
  MusicDownloadFormat? inputFormat,
  String? sourceCodec,
  int? maximumBytes,
}) async {
  if (token.isCancelled) throw token.cancelError!;
  if (video.musicFormat == MusicDownloadFormat.opus &&
      video.musicPolicy?.quality.targetBitrate == null &&
      _inputDemuxer(video, inputFormat) == 'matroska' &&
      (sourceCodec == null || sourceCodec.trim().isEmpty)) {
    if (usesLinuxStorage) {
      final probe = await probeLinuxMedia(input, token, demuxer: 'matroska');
      sourceCodec = probe
          .getStreams()
          .where((stream) => stream.getType() == 'audio')
          .firstOrNull
          ?.getCodec();
    } else {
      final session = await FFprobeKit.getMediaInformationFromCommandArguments([
        '-v',
        'error',
        '-of',
        'json',
        '-select_streams',
        'a:0',
        '-show_entries',
        'stream=codec_name',
        '-protocol_whitelist',
        'file',
        '-f',
        'matroska',
        '-i',
        input,
      ]);
      sourceCodec =
          session.getMediaInformation()?.getStreams().firstOrNull?.getCodec();
    }
    if (token.isCancelled) throw token.cancelError!;
    if (sourceCodec == null) {
      throw StateError('Could not identify the audio codec');
    }
  }
  final args = musicMuxArguments(
      input: input,
      output: output,
      video: video,
      inputFormat: inputFormat,
      sourceCodec: sourceCodec);
  if (maximumBytes != null) {
    args.insertAll(args.length - 1, ['-fs', maximumBytes.toString()]);
  }
  await runDownloadMux(args, token);
}

/// Joins native execution before the caller removes the input or output files.
Future<void> runDownloadMux(List<String> args, CancelToken token) async {
  if (token.isCancelled) throw token.cancelError!;
  if (usesLinuxStorage) return runLinuxMux(args, token);
  final session = await FFmpegSession.create(args);
  if (token.isCancelled) throw token.cancelError!;
  if (session.getSessionId() == null) {
    throw StateError('Could not create the download mux session');
  }
  var finished = false;
  Future<void>? cancelling;
  Timer? retry;
  void cancelMux() {
    if (finished || cancelling != null) return;
    cancelling = session.cancel().catchError((Object error) {
      Logger('DownloadMux').fine('Could not cancel the download mux', error);
    }).whenComplete(() => cancelling = null);
  }

  final execution = FFmpegKitConfig.ffmpegExecute(session);
  unawaited(token.whenCancel.then((_) {
    if (finished) return;
    cancelMux();
    // Native startup resets an earlier cancellation flag.
    retry =
        Timer.periodic(const Duration(milliseconds: 100), (_) => cancelMux());
  }));
  try {
    await execution;
  } finally {
    finished = true;
    retry?.cancel();
    await cancelling;
  }
  if (token.isCancelled) throw token.cancelError!;
  if (!((await session.getReturnCode())?.isValueSuccess() ?? false)) {
    String? output;
    try {
      output = await session.getAllLogsAsString(500);
    } catch (_) {
      // Preserve the original mux failure if native logs are unavailable.
    }
    if (output?.contains('No space left on device') ?? false) {
      throw const DownloadInsufficientSpace();
    }
    throw StateError('Could not mux the download');
  }
}
