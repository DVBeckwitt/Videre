import 'dart:convert';

import '../../network/tor_browser.dart';
import '../../network/youtube_privacy.dart';
import '../../settings/models/db/server.dart';
import '../../videos/models/adaptive_format.dart';
import '../../videos/models/caption.dart';
import '../../videos/models/video.dart';
import '../adaptive_dash_manifest.dart';
import '../media_source.dart';
import 'watch_cast_source.dart';

/// Paths are relative to this session's relay manifest. Upstream URLs and
/// request headers stay on the phone, including for the individual ranges.
class WatchCastAdaptive {
  final String manifest;
  final Map<String, WatchCastSource> resources;
  final Map<String, String> textResources;
  String get mime => 'application/dash+xml';

  WatchCastAdaptive._(this.manifest, Map<String, WatchCastSource> resources,
      Map<String, String> textResources)
      : resources = Map.unmodifiable(resources),
        textResources = Map.unmodifiable(textResources);
}

final _avcType = RegExp(r'^video/mp4;\s*codecs="avc1\.([0-9a-fA-F]{6})"$');
final _aacType = RegExp(r'^audio/mp4;\s*codecs="mp4a\.40\.2"$');
final _size = RegExp(r'^(\d+)x(\d+)$');
final _unsafePathPart = RegExp(r'[/\\%\x00-\x1f\x7f]');
final _language = RegExp(r'^[a-zA-Z]{2,8}(?:-[a-zA-Z0-9]{1,8}){0,4}$');
const _maxVideoRepresentations = 8;
const _maxAudioRepresentations = 3;
const _maxCaptionBytes = 256 * 1024;
const _maxManifestBytes = 32 * 1024;
const _captionPath = 'captions/0.vtt';

bool _compatibleVideo(AdaptiveFormat format) {
  final codec = _avcType.firstMatch(format.type.trim());
  final profile = codec?[1]?.substring(0, 2).toLowerCase();
  if (profile == null || !const {'42', '4d', '64'}.contains(profile)) {
    return false;
  }
  final level = int.parse(codec![1]!.substring(4), radix: 16);
  final size = _size.firstMatch(format.size ?? '');
  final width = int.tryParse(size?[1] ?? '');
  final height = int.tryParse(size?[2] ?? '');
  return level > 0 &&
      level <= 42 &&
      width != null &&
      height != null &&
      width > 0 &&
      height > 0 &&
      width <= 1920 &&
      height <= 1080 &&
      (format.fps == null || format.fps! >= 1 && format.fps! <= 60);
}

bool _castMediaPath(Uri destination, Uri origin) {
  if (destination.hasFragment ||
      isOfficialYoutubeUrl(destination) ||
      destination.pathSegments.any((part) =>
          part == '.' || part == '..' || _unsafePathPart.hasMatch(part))) {
    return false;
  }
  final sameOrigin = sameMediaOrigin(destination, origin);
  final prefix = sameOrigin ? origin.path.replaceFirst(RegExp(r'/+$'), '') : '';
  return [
    '$prefix/videoplayback',
    '$prefix/companion/videoplayback',
  ].any((path) =>
      destination.path == path || destination.path.startsWith('$path/'));
}

WatchCastSource? _resource(
    AdaptiveFormat format, String mime, Server server, Uri origin) {
  // The adaptive proxy flag keeps signed references on the selected endpoint.
  // Stock metadata sometimes names Googlevideo. Use the normal instance proxy
  // rewrite in that case instead of handing the YouTube origin to a receiver.
  final url = proxiedPlaybackMediaUrl(format.url, server, adaptive: true) ??
      proxiedPlaybackMediaUrl(format.url, server);
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null || !_castMediaPath(uri, origin)) return null;
  return (
    uri: uri,
    mime: mime,
    headers: Map.unmodifiable(mediaHeaders(server, url!) ?? const {}),
  );
}

/// Package the same indexed byte ranges Watch already understands into a small
/// VOD MPD. The receiver only sees token-scoped media and caption paths.
/// Unsupported and manifest-only sources can still try the progressive path.
Future<WatchCastAdaptive?> buildWatchCastAdaptive(
  Video video, {
  Future<String> Function(Caption)? loadCaption,
  bool Function()? isCurrent,
}) async {
  final server = (video.backendPlayback ?? video.playbackConnection)?.server;
  final origin = server == null ? null : Uri.tryParse(server.url);
  final length = video.lengthSeconds;
  if (server == null ||
      origin == null ||
      server.gatewayEnabled ||
      TorBrowser.isOnionAddress(origin) ||
      video.liveNow == true ||
      video.isUpcoming == true ||
      length == null ||
      length <= 0 ||
      isCurrent?.call() == false) {
    return null;
  }

  final formats = video.adaptiveFormats ?? const <AdaptiveFormat>[];
  final audio =
      formats.where((row) => _aacType.hasMatch(row.type.trim())).toList();
  // Alternate language tracks can reuse the same itag. Group only one audio
  // language, preferring the default or the original unlabelled track.
  final audioTrack = audio
          .where((row) => row.audioTrack?.audioIsDefault == true)
          .firstOrNull
          ?.audioTrack ??
      (audio.any((row) => row.audioTrack == null)
          ? null
          : audio.firstOrNull?.audioTrack);
  final byRawUrl = <String, ({AdaptiveFormat format, String mime})>{};
  for (final format in formats.where(_compatibleVideo)) {
    byRawUrl.putIfAbsent(format.url, () => (format: format, mime: 'video/mp4'));
  }
  for (final format
      in audio.where((row) => row.audioTrack?.id == audioTrack?.id)) {
    byRawUrl.putIfAbsent(format.url, () => (format: format, mime: 'audio/mp4'));
  }

  final resources = <String, WatchCastSource>{};
  final counts = <String, int>{};
  final manifest = buildAdaptiveDashManifest(
      formats: byRawUrl.values.map((candidate) => candidate.format),
      duration: Duration(seconds: length),
      requireConsecutiveRanges: true,
      resolveMediaUrl: (raw) {
        final candidate = byRawUrl[raw]!;
        final mime = candidate.mime;
        final count = counts[mime] ?? 0;
        final maximum = mime == 'video/mp4'
            ? _maxVideoRepresentations
            : _maxAudioRepresentations;
        if (count >= maximum) return null;
        final source = _resource(candidate.format, mime, server, origin);
        if (source == null) return null;
        final path = 'media/${resources.length}';
        resources[path] = source;
        counts[mime] = count + 1;
        return path;
      });
  if (manifest == null || manifest.length > _maxManifestBytes) return null;
  final caption = video.captions.firstOrNull;
  if (loadCaption == null || caption == null || isCurrent?.call() == false) {
    return isCurrent?.call() == false
        ? null
        : WatchCastAdaptive._(manifest, resources, const {});
  }

  try {
    // Fetch via the service's canonical caption endpoints on the active
    // route. Do not ask the shared player to open any advertised caption URL.
    final canonical = Caption(caption.label, caption.languageCode, '');
    final body =
        await loadCaption(canonical).timeout(const Duration(seconds: 3));
    if (isCurrent?.call() == false) return null;
    if (body.length > _maxCaptionBytes ||
        !body.startsWith('WEBVTT\n') ||
        utf8.encode(body).length > _maxCaptionBytes) {
      return WatchCastAdaptive._(manifest, resources, const {});
    }
    final language = caption.languageCode ?? '';
    final languageAttribute =
        _language.hasMatch(language) ? ' lang="$language"' : '';
    const marker = '</Period></MPD>';
    final withCaption = manifest.replaceFirst(
        marker,
        '<AdaptationSet contentType="text" mimeType="text/vtt"$languageAttribute>'
        '<Role schemeIdUri="urn:mpeg:dash:role:2011" value="subtitle"/>'
        '<Representation id="subtitle" bandwidth="256">'
        '<BaseURL>$_captionPath</BaseURL></Representation>'
        '</AdaptationSet>$marker');
    return WatchCastAdaptive._(withCaption, resources, {_captionPath: body});
  } catch (_) {
    // An unavailable caption never prevents an admitted A/V handoff.
    return isCurrent?.call() == false
        ? null
        : WatchCastAdaptive._(manifest, resources, const {});
  }
}
