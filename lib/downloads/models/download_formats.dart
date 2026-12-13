import 'dart:convert';

import 'package:clipious/player/media_source.dart';
import 'package:clipious/player/models/video_quality.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/video.dart';

import 'music_offline_policy.dart';

/// Stored in the download job's quality field for Music's audio-only action.
const highestAudioDownloadQuality = 'highest-audio';

/// Format-pick intent instead of expiring URLs or a backend's byte identity.
String downloadRenditionSelection(DownloadContainer container,
        AdaptiveFormat? video, AdaptiveFormat? audio, Caption? caption) =>
    jsonEncode([
      container.name,
      video?.qualityLabel,
      audio?.audioTrack?.id,
      caption?.label,
      caption?.languageCode,
    ]);

({DownloadContainer? container, String? quality, String? audioTrackId})?
    parseDownloadRenditionSelection(String? value) {
  if (value == null) return null;
  try {
    if (jsonDecode(value)
        case [
          final String container,
          final String? quality,
          final String? audioTrackId,
          _,
          _,
        ]) {
      return (
        container: DownloadContainer.values.asNameMap()[container],
        quality: quality,
        audioTrackId: audioTrackId,
      );
    }
  } on FormatException {
    return null;
  }
  return null;
}

String? downloadMediaUrl(String source, Server server,
    {bool Function(Uri)? admitsCompanion}) {
  final parsed = resolveMediaReference(source, server);
  if (parsed == null) return null;
  final local = validatedMediaUrl(proxyMediaUrl(parsed, server), server);
  if (local != null) return local;
  return admitsCompanion?.call(Uri.parse(parsed)) == true ? parsed : null;
}

final _codecParameter = RegExp(
    r'(?:^|;)\s*codecs\s*=\s*(?:"([^"]*)"|([^;]*))(?=\s*(?:;|$))',
    caseSensitive: false);
final _aacCodec = RegExp(r'^(?:aac|mp4a\.40\.(?:1|2|3|4|5|17|23|29|39))$');

List<String> _declaredCodecs(String type) {
  final parameter = _codecParameter.firstMatch(type);
  final value = parameter?.group(1) ?? parameter?.group(2);
  return value == null
      ? []
      : value.toLowerCase().split(',').map((codec) => codec.trim()).toList();
}

/// A progressive MP4 can supply the selected audio when there is no separate
/// audio. Only a completed recording is suitable for local audio extraction.
({String url, int? size})? progressiveDownloadAudio(Video video, Server server,
    {bool Function(Uri)? admitsCompanion, Set<String>? musicTrackUrls}) {
  if (video.liveNow == true || video.isUpcoming == true) return null;
  for (final stream in video.formatStreams ?? const <FormatStream>[]) {
    if (stream.isLegacyHd720 ||
        (musicTrackUrls == null &&
            stream.audioTrack?.audioIsDefault == false) ||
        stream.type.split(';').first.trim().toLowerCase() != 'video/mp4') {
      continue;
    }
    final codecs = _declaredCodecs(stream.type);
    // Invidious itag 18 is a combined AVC/AAC stream. Other renditions need
    // an explicit AAC codec; video-only MP4 is not an audio fallback.
    final hasAacAudio =
        codecs.isEmpty ? stream.itag == '18' : codecs.any(_aacCodec.hasMatch);
    if (!hasAacAudio) continue;
    final url =
        downloadMediaUrl(stream.url, server, admitsCompanion: admitsCompanion);
    if (url == null || musicTrackUrls?.contains(url) == false) continue;
    final size = int.tryParse(Uri.parse(url).queryParameters['clen'] ?? '');
    return (url: url, size: size != null && size > 0 ? size : null);
  }
  return null;
}

enum DownloadContainer {
  webm,
  mp4;

  String extension(bool audioOnly) => this == mp4 && audioOnly ? 'm4a' : name;

  String mimeType(bool audioOnly) => '${audioOnly ? 'audio' : 'video'}/$name';

  bool acceptsResponseType(String? contentType) {
    final mime = contentType?.split(';').first.trim().toLowerCase() ?? '';
    // Proxies can omit the type, serve bytes generically, or label an
    // audio-only file by its container (e.g. video/webm for a .webm file).
    if (mime.isEmpty ||
        mime == 'application/octet-stream' ||
        mime == 'binary/octet-stream') {
      return true;
    }
    return mime == 'audio/$name' ||
        mime == 'video/$name' ||
        mime == 'application/$name' ||
        (this == mp4 &&
            const {'audio/m4a', 'audio/x-m4a', 'video/x-m4v'}.contains(mime));
  }

  static DownloadContainer? forVideo(AdaptiveFormat format) =>
      switch ((_mimeType(format), format.encoding?.toLowerCase())) {
        ('video/webm', 'vp9') => webm,
        ('video/mp4', 'h264') => mp4,
        _ => null,
      };

  static DownloadContainer? forAudio(AdaptiveFormat format) {
    final mime = _mimeType(format);
    if (mime == 'audio/webm') return webm;
    if (mime != 'audio/mp4') return null;
    final encoding = format.encoding?.trim().toLowerCase();
    if (encoding != null && encoding.isNotEmpty) {
      return _aacCodec.hasMatch(encoding) ? mp4 : null;
    }
    final codecs = _declaredCodecs(format.type);
    return codecs.length == 1 && _aacCodec.hasMatch(codecs.single) ? mp4 : null;
  }

  static String _mimeType(AdaptiveFormat format) =>
      format.type.split(';').first.trim().toLowerCase();
}

/// The sheet and worker must agree on pairs that can be muxed with stream copy.
class DownloadFormats {
  final List<AdaptiveFormat> _formats;
  final _audio = <DownloadContainer, AdaptiveFormat>{};
  final int? _targetAudioBitrate;

  DownloadFormats(List<AdaptiveFormat>? formats,
      {String? audioTrackId,
      MusicOfflineQuality? musicQuality,
      Set<String> unavailableAudioItags = const {}})
      : this._(formats ?? const [],
            audioTrackId: audioTrackId,
            musicQuality: musicQuality,
            unavailableAudioItags: unavailableAudioItags);

  /// Rank download formats after playback has selected one Music track.
  DownloadFormats.musicTrack(Iterable<AdaptiveFormat> formats,
      {MusicOfflineQuality? musicQuality,
      Set<String> unavailableAudioItags = const {}})
      : this._(formats.toList(),
            musicTrackSelected: true,
            musicQuality: musicQuality,
            unavailableAudioItags: unavailableAudioItags);

  DownloadFormats._(this._formats,
      {String? audioTrackId,
      bool musicTrackSelected = false,
      MusicOfflineQuality? musicQuality,
      required Set<String> unavailableAudioItags})
      : _targetAudioBitrate = musicQuality?.targetBitrate {
    final selected =
        musicTrackSelected ? null : audioTrackId ?? _defaultTrackId;
    for (final format in _formats) {
      final container = DownloadContainer.forAudio(format);
      if (container == null ||
          (!musicTrackSelected && format.audioTrack?.id != selected) ||
          unavailableAudioItags.contains(format.itag)) {
        continue;
      }
      final current = _audio[container];
      if (current == null || _prefersAudio(format, current)) {
        _audio[container] = format;
      }
    }
  }

  String? get _defaultTrackId {
    if (_formats.any((format) =>
        DownloadContainer.forAudio(format) != null &&
        format.audioTrack == null)) {
      return null;
    }
    final tracks = audioTracks;
    return tracks.where((track) => track.audioIsDefault).firstOrNull?.id ??
        tracks.firstOrNull?.id;
  }

  List<AudioTrack> get audioTracks {
    final tracks = <String, AudioTrack>{};
    for (final format in _formats) {
      final track = format.audioTrack;
      if (DownloadContainer.forAudio(format) != null && track != null) {
        tracks.putIfAbsent(track.id, () => track);
      }
    }
    return tracks.values.toList();
  }

  DownloadContainer? get audioContainer =>
      DownloadContainer.values.where(_audio.containsKey).firstOrNull;

  DownloadContainer? get preferredBitrateAudioContainer {
    final available = DownloadContainer.values.where(_audio.containsKey);
    if (available.isEmpty) return null;
    // Keep the existing container preference when the rates are equal or unknown.
    return available.reduce((best, next) =>
        _prefersAudio(_audio[next]!, _audio[best]!) ? next : best);
  }

  bool _prefersAudio(AdaptiveFormat candidate, AdaptiveFormat current) {
    final bitrate = _bitrate(candidate);
    final currentBitrate = _bitrate(current);
    final target = _targetAudioBitrate;
    if (target == null) return bitrate > currentBitrate;
    if (bitrate <= 0 || currentBitrate <= 0) return bitrate > currentBitrate;
    if (bitrate <= target) {
      return currentBitrate > target || bitrate > currentBitrate;
    }
    return currentBitrate > target && bitrate < currentBitrate;
  }

  AdaptiveFormat? audioFor(DownloadContainer? container) => _audio[container];

  List<AdaptiveFormat> videoOptions({DownloadContainer? container}) {
    final byQuality = <String, AdaptiveFormat>{};
    // Keep the existing WebM choice when both containers offer the same label.
    for (final candidate in DownloadContainer.values) {
      if ((container != null && container != candidate) ||
          !_audio.containsKey(candidate)) {
        continue;
      }
      for (final format in _formats) {
        final label = format.qualityLabel;
        if (label != null &&
            label.trim().isNotEmpty &&
            DownloadContainer.forVideo(format) == candidate) {
          byQuality.putIfAbsent(label, () => format);
        }
      }
    }
    return byQuality.values.toList()
      ..sort((a, b) => (_height(a) ?? 0).compareTo(_height(b) ?? 0));
  }

  AdaptiveFormat? videoFor(String quality,
      {DownloadContainer? container, bool exactOnly = false}) {
    final videos = videoOptions(container: container);
    final exact = videos.where((format) => format.qualityLabel == quality);
    if (exact.isNotEmpty) return exact.first;
    if (exactOnly) return null;
    final index = preferredVideoQualityIndex(
        videos.map(_height).toList(), videoQualityHeight(quality));
    return index == null ? videos.firstOrNull : videos[index];
  }

  static int? _height(AdaptiveFormat format) =>
      videoQualityHeight(format.qualityLabel!);

  static int _bitrate(AdaptiveFormat format) =>
      int.tryParse(format.bitrate ?? '') ?? 0;
}
