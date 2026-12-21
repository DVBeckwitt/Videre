import 'package:flutter/foundation.dart';

import '../network/media_companion.dart';
import '../settings/models/db/server.dart';
import '../videos/models/video.dart';
import 'adaptive_dash_manifest.dart';
import 'media_source.dart';
import 'models/watch_audio_track.dart';

/// ChocolateMoo's published Android VOD slots may overlap. Its indexed
/// manifest is eligible only for a single audio track on the instance.
bool supportsWatchIndexedDash(Video video, Server server, String? dash) {
  final manifest = dash == null ? null : Uri.tryParse(dash);
  return manifest != null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      isChocolateMooInstance(server) &&
      video.liveNow != true &&
      video.isUpcoming != true &&
      !hasRepeatedAudioItag(video.adaptiveFormats ?? const []) &&
      (video.adaptiveFormats
                  ?.where((format) =>
                      format.type.trim().toLowerCase().startsWith('audio/'))
                  .map((format) => watchAudioTrackId(format.audioTrack))
                  .toSet()
                  .length ??
              0) <=
          1 &&
      validatedMediaUrl(dash, server) != null &&
      manifest.path == '/api/manifest/dash/id/${video.videoId}';
}

String? buildWatchDashManifest(Video video, Server server, Uri manifestUri,
        {bool allowCompanionTracks = false,
        bool instanceIndexesOnly = false,
        VoidCallback? onBlockedMediaOrigin}) =>
    buildAdaptiveDashManifest(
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
  final manifest = supportsWatchIndexedDash(video, server, dash)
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
