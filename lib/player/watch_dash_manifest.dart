import 'package:flutter/foundation.dart';

import '../network/media_companion.dart';
import '../network/nerdvpn_access.dart';
import '../settings/models/db/server.dart';
import '../videos/models/adaptive_format.dart';
import '../videos/models/video.dart';
import 'adaptive_dash_manifest.dart';
import 'media_source.dart';
import 'models/playback_recovery.dart';
import 'models/watch_audio_track.dart';

/// A public VOD can have complete indexed tracks but no published player URL.
/// The base is only an identity for the inline MPD. Every track is absolute.
({String baseUrl, String content})? fallbackWatchDashManifest(
    Video video, Server server,
    {VoidCallback? onBlockedMediaOrigin}) {
  final formats = video.adaptiveFormats;
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      formats == null ||
      formats.isEmpty ||
      video.dashUrl?.trim().isNotEmpty == true ||
      video.hlsUrl?.trim().isNotEmpty == true ||
      video.formatStreams?.isNotEmpty == true ||
      !isKnownPublicRecording(video) ||
      video.liveNow == true ||
      video.isUpcoming == true ||
      video.musicMetadata != null ||
      !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(video.videoId) ||
      server.gatewayEnabled ||
      server.backendSelector != null ||
      isChocolateMooInstance(server) ||
      isNadekoPlaybackOrigin(server) ||
      NerdVpnAccess.supports(server)) {
    return null;
  }
  final instance = mediaCompanionInstanceAddress(server);
  if (instance == null || watchAdaptiveAudioIds(video).length != 1) {
    return null;
  }
  final base = Uri.parse(instance);
  final hasCompanion = mediaCompanionContext(server) != null;
  var blocked = false;
  final content = buildAdaptiveDashManifest(
      formats: formats,
      duration: Duration(seconds: video.lengthSeconds ?? 0),
      requireConsecutiveRanges: true,
      requireAllVideoFormats: true,
      resolveMediaUrl: (value) {
        final url = resolveMediaReference(value, server);
        if (url == null) return null;
        final uri = Uri.parse(url);
        if (uri.hasFragment || !uri.path.endsWith('/videoplayback')) {
          return null;
        }
        if (sameMediaOrigin(base, uri) ||
            (hasCompanion && allowsMediaCompanion(server, uri))) {
          return url;
        }
        blocked = true;
        if (parseMediaCompanionOrigin(uri.origin) != null) {
          onBlockedMediaOrigin?.call();
        }
        return null;
      });
  return blocked || content == null
      ? null
      : (
          baseUrl: '$instance/api/manifest/dash/id/${video.videoId}',
          content: content
        );
}

/// ChocolateMoo's published Android VOD slots may overlap. Its indexed
/// manifest is eligible only for a single audio track on the instance.
Video? chocolateMooWatchIndexes(Video video, Server server, String? dash,
    {bool allowStandardAudio = false}) {
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      video.liveNow == true ||
      video.isUpcoming == true ||
      dash == null ||
      !isChocolateMooInstance(server) ||
      validatedMediaUrl(dash, server) == null ||
      Uri.parse(dash).path != '/api/manifest/dash/id/${video.videoId}') {
    return null;
  }
  final formats = video.adaptiveFormats ?? const <AdaptiveFormat>[];
  if (!hasRepeatedAudioItag(formats)) {
    return watchAdaptiveAudioIds(video).length <= 1 ? video : null;
  }
  return allowStandardAudio &&
          video.canRoutePublicly &&
          !formats.any((f) => f.audioTrack != null) &&
          video.formatStreams?.any((f) => f.audioTrack != null) != true
      ? _watchIndexSource(video, server)
      : null;
}

Set<String?> watchAdaptiveAudioIds(Video video) => {
      for (final format in video.adaptiveFormats ?? const <AdaptiveFormat>[])
        if (_audio(format)) watchAudioTrackId(format.audioTrack)
    };

bool _audio(AdaptiveFormat format) =>
    format.type.trim().toLowerCase().startsWith('audio/');

// A DRC twin changes loudness. Keep the original signed URL only when every
// compressed rendition has an unambiguous match and no language is encoded.
Video? _watchIndexSource(Video video, Server server, {bool fallback = false}) {
  const selectors = {
    'lang',
    'language',
    'track',
    'track_id',
    'audiotrack',
    'audiotrackid',
    'audio_track_id',
    'audio_track',
    'vlang',
    'drc'
  };
  final formats = video.adaptiveFormats ?? const <AdaptiveFormat>[];
  final requireVideoIdentity = NerdVpnAccess.supports(server);
  final standard = <String, AdaptiveFormat>{};
  final compressed = <String, AdaptiveFormat>{};
  String? recording;
  for (final format in formats) {
    final uri = Uri.tryParse(format.url);
    if (uri == null ||
        !fallback && (uri.hasFragment || uri.path != '/videoplayback')) {
      return null;
    }
    final query = mediaPlaybackParameters(uri, includePlaybackPath: fallback);
    if (query == null || query.keys.any(isMediaSliceParameter)) return null;
    final audio = _audio(format);
    if (!audio && !requireVideoIdentity) continue;
    final id = query['id']?.singleOrNull;
    // Legacy fallback URLs may omit identity, but cannot contradict it.
    if ((!fallback || query.containsKey('id')) &&
        (id == null || id.isEmpty || recording != null && id != recording)) {
      return null;
    }
    if ((!fallback || query.containsKey('itag')) &&
        query['itag']?.singleOrNull != format.itag) {
      return null;
    }
    recording ??= id;
    if (fallback) continue;
    if (validatedMediaUrl(format.url, server) == null) return null;
    if (!audio) continue;
    final tags = query['xtags'];
    if (query.keys.any((key) =>
            selectors.contains(key.toLowerCase()) ||
            key != 'xtags' && key.toLowerCase() == 'xtags') ||
        tags != null && tags.singleOrNull != 'drc=1') {
      return null;
    }
    final group = tags == null ? standard : compressed;
    if (group.containsKey(format.itag)) return null;
    group[format.itag] = format;
  }
  if (compressed.isEmpty) return video;
  if (compressed.values.any((f) => standard[f.itag]?.type != f.type)) {
    return null;
  }
  return video.copyWith(adaptiveFormats: [
    for (final format in formats)
      if (compressed[format.itag] != format) format,
  ]);
}

String? buildWatchDashManifest(Video video, Server server, Uri manifestUri,
    {bool allowCompanionTracks = false,
    bool instanceIndexesOnly = false,
    VoidCallback? onBlockedMediaOrigin}) {
  if (isNerdVpnPublicUrl(server.url) && NerdVpnAccess.supports(server)) {
    final source =
        _watchIndexSource(video, server, fallback: !instanceIndexesOnly);
    if (source == null) return null;
    video = source;
  }
  final instance = Uri.tryParse(server.url);
  return buildAdaptiveDashManifest(
    formats: video.adaptiveFormats ?? const [],
    duration: Duration(seconds: video.lengthSeconds ?? 0),
    requireConsecutiveRanges: instanceIndexesOnly,
    requireAllVideoFormats: instanceIndexesOnly,
    resolveMediaUrl: (value) {
      final url = resolveMediaReference(value, server);
      if (url == null) return null;
      final track = Uri.parse(url);
      if (isMediaCompanionAccountRoute(track)) return null;
      if (instanceIndexesOnly &&
          (!sameMediaOrigin(track, manifestUri) ||
              track.path != '/videoplayback')) {
        return null;
      }
      if (instance != null &&
          sameMediaOrigin(track, instance) &&
          sameMediaOrigin(track, manifestUri)) {
        return url;
      }
      if (allowCompanionTracks && allowsMediaCompanion(server, track)) {
        return url;
      }
      final target = proxiedPlaybackMediaUrl(url, server,
          onBlockedMediaOrigin: onBlockedMediaOrigin);
      return target != null && sameMediaOrigin(Uri.parse(target), manifestUri)
          ? target
          : null;
    },
  );
}

/// ChocolateMoo can advertise a playable HLS soundtrack alongside broken
/// progressive renditions. The published VOD DASH endpoint may select another
/// companion or overlap segments, so only a complete indexed MPD from the
/// admitted metadata is eligible here. Building this plan makes no requests.
({String? hlsUrl, String? dashUrl, String? inlineDashManifest})
    chocolateMooMusicManifestSources(
  Video video,
  Server server, {
  bool selectedOriginOnly = false,
  VoidCallback? onBlockedMediaOrigin,
}) {
  if (kIsWeb ||
      defaultTargetPlatform != TargetPlatform.android ||
      !isChocolateMooInstance(server) ||
      !video.canRoutePublicly ||
      video.liveNow == true ||
      video.isUpcoming == true ||
      video.downloadPlaybackOnly ||
      video.explicitMusicDownload != null) {
    return (hlsUrl: null, dashUrl: null, inlineDashManifest: null);
  }

  String? admit(String? value) {
    final target = proxiedPlaybackMediaUrl(value, server,
        adaptive: true, onBlockedMediaOrigin: onBlockedMediaOrigin);
    return selectedOriginOnly ? validatedMediaUrl(target, server) : target;
  }

  final hls = admit(video.hlsUrl);
  final hlsPath = hls == null ? null : Uri.parse(hls).path;
  final hlsUrl = hlsPath != null &&
          (hlsPath.endsWith('.m3u8') ||
              hlsPath.startsWith('/api/manifest/hls_playlist/') ||
              hlsPath.startsWith('/api/manifest/hls_variant/'))
      ? hls
      : null;
  final dash = admit(video.dashUrl);
  final manifest = chocolateMooWatchIndexes(video, server, dash) != null
      ? buildWatchDashManifest(video, server, Uri.parse(dash!),
          allowCompanionTracks: !selectedOriginOnly,
          onBlockedMediaOrigin: onBlockedMediaOrigin)
      : null;
  return (
    hlsUrl: hlsUrl,
    dashUrl: manifest == null ? null : dash,
    inlineDashManifest: manifest,
  );
}
