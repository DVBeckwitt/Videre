import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:logging/logging.dart';
import 'package:river_player/river_player.dart';
import 'package:videre_proxy/videre_proxy.dart' show PlaybackCache;
import 'package:xml/xml.dart';

import '../../globals.dart';
import '../../downloads/services/download_playback_source.dart';
import '../../main.dart';
import '../../network/gateway_session_bridge.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/media_companion.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/network_proxy.dart';
import '../../network/playback_network_handoff.dart';
import '../../network/tor_browser.dart';
import '../../service.dart' show watchPreviewMetadataLifetime;
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/pretty_bytes.dart';
import '../../videos/models/adaptive_format.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../watch_dash_manifest.dart';
import '../media_source.dart';
import '../models/backend_playback.dart';
import '../models/media_command.dart';
import '../models/playback_pitch.dart';
import '../models/playback_queue.dart';
import '../models/playback_cache_identity.dart';
import '../models/playback_instance_fallback.dart';
import '../models/playback_recovery.dart';
import '../models/recording_playback_failure.dart';
import '../models/video_quality.dart';
import '../models/watch_audio_track.dart';
import '../services/paused_media_decoder_slot.dart';
import '../services/watch_local_subtitles.dart';
import '../views/components/player_controls.dart';
import '../views/components/subtitle_failure_notice.dart';
import '../views/tv/components/player_controls.dart';
import 'interfaces/media_player.dart';
import 'player.dart' show PlayerCubit;

part 'video_player.freezed.dart';

final log = Logger('VideoPlayer');
const _maxPlaybackSources = 10;

bool _isCrossProfileFallback(BackendPlayback? route) =>
    route != null &&
    route.isInstanceFallback &&
    route.server.profileId != route.preferredServer.profileId;

typedef WatchSubtitleTimingTarget = ({
  String videoId,
  int generation,
  String profileId,
  int sessionRevision,
});

String _subtitleTimingKey(String videoId) => 'watch-subtitle-timing-$videoId';

Map<String, String>? _compatibleResolutions(
  Server server,
  Map<String, String>? resolutions,
  Map<String, String>? sourceHeaders,
) {
  if (resolutions == null) return null;

  final compatible = Map.fromEntries(
    resolutions.entries.where((entry) {
      final resolutionHeaders = mediaHeaders(server, entry.value);
      return mapEquals(resolutionHeaders, sourceHeaders);
    }),
  );
  return compatible.isEmpty ? null : compatible;
}

String _streamLabel(Iterable<String?> candidates) {
  for (final candidate in candidates) {
    final label = candidate?.trim();
    if (label != null && label.isNotEmpty) return label;
  }
  return 'unknown';
}

String _sourceKey(String url) {
  final uri = Uri.parse(url).normalizePath();
  final defaultPort = (uri.scheme == 'http' && uri.port == 80) ||
      (uri.scheme == 'https' && uri.port == 443);
  return uri
      .replace(
        scheme: uri.scheme.toLowerCase(),
        host: uri.host.toLowerCase(),
        port: defaultPort ? 0 : uri.port,
        fragment: '',
      )
      .toString();
}

PlaybackCacheCompanionPolicy _watchCompanionCachePolicy(
        BackendPlayback? route) =>
    route?.requiresFreshMedia == true
        ? PlaybackCacheCompanionPolicy.refresh
        : PlaybackCacheCompanionPolicy.scoped;

List<BetterPlayerDataSource> _buildPlaybackDataSources(
  Video video,
  Server server, {
  required bool preferDash,
  required bool preferProgressiveStartup,
  int? preferredQuality,
  String? playbackCacheSession,
  String? preferredAudioTrack,
  String? lastSubtitle,
  void Function()? onBlockedMediaOrigin,
  VoidCallback? onBlockedIndexedMediaOrigin,
  bool Function()? crossProfileIsCurrent,
}) {
  final sources = <BetterPlayerDataSource>[];
  final route = video.backendPlayback ?? video.playbackConnection;
  final mediaCompanions =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? mediaCompanionContext(server)
          : null;
  final cacheSession = playbackCacheSession ??
      '${DateTime.now().microsecondsSinceEpoch}:${identityHashCode(video)}';
  // Fallback URLs share one immutable metadata snapshot. Build its resource
  // index once, keeping the selected resource and grants local to each URL.
  final cacheBatch = PlaybackCacheBatch();
  final seen = <String>{};
  late final subtitles = video.captions.map((caption) {
    return BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      contentLoader: () async {
        if (crossProfileIsCurrent != null) {
          if (!crossProfileIsCurrent()) {
            throw StateError('The playback connection changed.');
          }
          return service.getSharedPlaybackCaptions(video.videoId, caption,
              server: server, isCurrent: crossProfileIsCurrent);
        }
        return service.getPlaybackCaptions(video.videoId, caption,
            server: server);
      },
      name: caption.label,
      selectedByDefault: caption.label == lastSubtitle,
    );
  }).toList();

  void add(String url, BetterPlayerVideoFormat format,
      {Map<String, String>? resolutions, String? inlineManifest}) {
    if (sources.length >= _maxPlaybackSources || !seen.add(_sourceKey(url))) {
      return;
    }
    final headers = mediaHeaders(server, url);
    sources.add(BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      url,
      videoFormat: format,
      inlineDashManifest: inlineManifest,
      useAsmsAudioTracks: inlineManifest == null,
      liveStream: video.liveNow,
      subtitles: subtitles,
      resolutions: _compatibleResolutions(server, resolutions, headers),
      headers: headers,
      mediaCompanions: mediaCompanions,
      trackManifestLoader: mediaCompanions == null
          ? null
          : (url) => service.dashManifestResolver
              .loadTrackManifest(url, server, isCurrent: crossProfileIsCurrent),
      playbackCache: crossProfileIsCurrent == null
          ? playbackCacheIdentity(
              video: video,
              server: server,
              sourceUrl: url,
              batch: cacheBatch,
              mediaCompanions: mediaCompanions != null,
              companionPolicy: _watchCompanionCachePolicy(route),
              sessionId: cacheSession)
          : null,
      useAsmsSubtitles: false,
    ));
  }

  String? admit(String? value, {bool adaptive = false}) =>
      proxiedPlaybackMediaUrl(value, server,
          adaptive: adaptive, onBlockedMediaOrigin: onBlockedMediaOrigin);
  final linux = !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
  final dash = admit(video.dashUrl, adaptive: true);
  final hls = linux ? null : admit(video.hlsUrl, adaptive: true);
  final manifestUri = dash == null ? null : Uri.parse(dash);
  final chocolateIndexes = chocolateMooWatchIndexes(video, server, dash,
      allowStandardAudio:
          preferredAudioTrack == null && route?.server == server);
  final avoidPublishedChocolateMooDash =
      chocolateIndexes != null && video.canRoutePublicly;
  var indexedOriginBlocked = false;
  final indexedManifest = chocolateIndexes != null &&
          (preferredAudioTrack == null ||
              video.adaptiveFormats?.any((format) =>
                      format.type.toLowerCase().startsWith('audio/') &&
                      watchAudioTrackId(format.audioTrack) ==
                          preferredAudioTrack) ==
                  true) &&
          route?.server == server &&
          (avoidPublishedChocolateMooDash ||
              selectedChocolateMooCompanion(server) != null)
      ? buildWatchDashManifest(chocolateIndexes, server, manifestUri!,
          allowCompanionTracks: mediaCompanions != null,
          onBlockedMediaOrigin: () => indexedOriginBlocked = true)
      : null;
  if (avoidPublishedChocolateMooDash &&
      indexedManifest == null &&
      indexedOriginBlocked) {
    onBlockedIndexedMediaOrigin?.call();
  }

  final availableAudio = <String, AudioTrack>{
    for (final format in video.adaptiveFormats ?? const [])
      if (format.audioTrack != null) format.audioTrack!.id: format.audioTrack!,
    for (final format in video.formatStreams ?? const [])
      if (format.audioTrack != null) format.audioTrack!.id: format.audioTrack!,
  };
  final availableTracks = [
    for (final entry in availableAudio.entries)
      (id: entry.key, label: entry.value.displayName)
  ];
  final defaultTracks =
      availableAudio.values.where((track) => track.audioIsDefault);
  final automaticProgressiveTrack = defaultTracks.isNotEmpty
      ? defaultTracks.singleOrNull?.id
      : availableTracks
          .where((track) => watchAudioIsOriginal(track.label))
          .singleOrNull
          ?.id;
  final preferredProgressiveTrack =
      preferredWatchAudioTrack(preferredAudioTrack, availableTracks) ??
          automaticProgressiveTrack;
  final ordinaryStreams = <({String resolution, String url, bool isVideo})>[];
  final matchingStreams = <({String resolution, String url, bool isVideo})>[];
  final streamUrls = <String>{};
  for (final stream in (video.formatStreams ?? []).reversed) {
    if (stream.isLegacyHd720) continue;
    final isVideo = stream.type.toLowerCase().startsWith('video/');
    final mayMatch = isVideo &&
        preferredProgressiveTrack != null &&
        watchAudioTrackId(stream.audioTrack) == preferredProgressiveTrack;
    if (ordinaryStreams.length == _maxPlaybackSources &&
        (!mayMatch || matchingStreams.length == _maxPlaybackSources)) {
      continue;
    }
    final safeUrl = admit(stream.url);
    if (safeUrl == null) continue;
    final key = _sourceKey(safeUrl);
    if (streamUrls.contains(key)) continue;
    final matches = mayMatch &&
        watchAudioTrackIdForProgressiveUrl(video, server, safeUrl) ==
            preferredProgressiveTrack;
    final target = matches ? matchingStreams : ordinaryStreams;
    if (target.length == _maxPlaybackSources) continue;
    streamUrls.add(key);
    final resolution = _streamLabel([
      stream.resolution,
      stream.qualityLabel,
      stream.quality,
      stream.itag,
    ]);
    target.add((resolution: resolution, url: safeUrl, isVideo: isVideo));
    if (preferredProgressiveTrack == null &&
        target.length == _maxPlaybackSources) {
      break;
    }
  }
  final streams = [...matchingStreams, ...ordinaryStreams];
  // ChocolateMoo's published VOD slots can return overlapping segments.
  // Without usable indexes, try a combined stream, HLS or an admitted backup.
  final nerdVpn = NerdVpnAccess.supports(server);
  final nerdVpnIndexes = nerdVpn &&
      isNerdVpnPublicUrl(server.url) &&
      hls == null &&
      route != null &&
      !route.manualSelection &&
      route.isFirstPlaybackAttempt;
  final preferDashBeforeHls = preferDash &&
      dash != null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      video.canRoutePublicly &&
      video.liveNow != true &&
      video.isUpcoming != true &&
      (preferredAudioTrack == null || indexedManifest != null) &&
      !server.gatewayEnabled &&
      (!nerdVpn || nerdVpnIndexes) &&
      !TorBrowser.isOnionAddress(Uri.parse(server.url)) &&
      crossProfileIsCurrent == null &&
      (indexedManifest != null ||
          (!avoidPublishedChocolateMooDash &&
              route?.refreshesCompanionMedia != true));
  if (hls != null && !preferDashBeforeHls) {
    add(hls, BetterPlayerVideoFormat.hls);
  }

  // An ordinary Invidious response can already contain everything needed to
  // start DASH. Only use its own signed streams on this path. Keep the server
  // MPD for labeled audio, special routing, missing indexes and decoder retry.
  final instanceManifest = preferDashBeforeHls &&
          manifestUri != null &&
          manifestUri.path == '/api/manifest/dash/id/${video.videoId}' &&
          validatedMediaUrl(dash, server) != null &&
          route != null &&
          route.server == server &&
          !route.isInstanceFallback &&
          !route.requiresFreshMedia &&
          !isChocolateMooInstance(server) &&
          !isNadekoPlaybackOrigin(server) &&
          (server.backendSelector == null || nerdVpnIndexes) &&
          preferredAudioTrack == null &&
          video.musicMetadata == null &&
          video.adaptiveFormats != null &&
          availableAudio.isEmpty
      ? buildWatchDashManifest(video, server, manifestUri,
          instanceIndexesOnly: true)
      : null;

  void addDash() {
    if (linux) {
      // The Linux transport can rewrite a generated static MPD. A published
      // manifest might contain references outside the selected instance.
      if (video.liveNow == true ||
          video.isUpcoming == true ||
          crossProfileIsCurrent != null ||
          video.adaptiveFormats == null) {
        return;
      }
      final base = manifestUri ??
          Uri.parse(server.url)
              .resolve('/api/manifest/dash/id/${video.videoId}');
      final ids = watchAdaptiveAudioIds(video);
      if (ids.length > 1 && !ids.contains(preferredProgressiveTrack)) return;
      final selected = ids.length <= 1
          ? video
          : video.copyWith(
              adaptiveFormats: video.adaptiveFormats!
                  .where((format) =>
                      !format.type.toLowerCase().startsWith('audio/') ||
                      watchAudioTrackId(format.audioTrack) ==
                          preferredProgressiveTrack)
                  .toList());
      final content = buildWatchDashManifest(selected, server, base,
          onBlockedMediaOrigin: onBlockedMediaOrigin);
      if (content != null) {
        add(base.toString(), BetterPlayerVideoFormat.dash,
            inlineManifest: content);
      }
      return;
    }
    if (dash == null ||
        (indexedManifest == null && avoidPublishedChocolateMooDash)) {
      return;
    }
    final index = sources.length;
    add(dash, BetterPlayerVideoFormat.dash);
    final manifest = indexedManifest ?? instanceManifest;
    if (sources.length == index || manifest == null) return;
    final indexed = sources[index]
        .copyWith(inlineDashManifest: manifest, useAsmsAudioTracks: false);
    if (avoidPublishedChocolateMooDash) {
      sources[index] = indexed;
    } else if (sources.length < _maxPlaybackSources) {
      sources.insert(index, indexed);
    }
  }

  // NerdVPN's signed DASH route adds a watch request and separate audio/video
  // buffering. Try one suitable combined stream, then keep DASH next in line.
  var selectedStartupStream = preferDash &&
          preferProgressiveStartup &&
          hls == null &&
          dash != null &&
          video.liveNow != true &&
          (video.lengthSeconds ?? 0) > 0
      ? streams.where((stream) {
          final height = videoQualityHeight(stream.resolution);
          return stream.isVideo &&
              height != null &&
              height > 0 &&
              (preferredQuality == null || height == preferredQuality) &&
              _sourceKey(stream.url) != _sourceKey(dash);
        }).firstOrNull
      : null;
  if (selectedStartupStream != null &&
      !matchingStreams.contains(selectedStartupStream)) {
    final matchingStartup = matchingStreams
        .where((stream) => _sourceKey(stream.url) != _sourceKey(dash!))
        .toList();
    final index = preferredVideoQualityIndex(
        matchingStartup.map((s) => videoQualityHeight(s.resolution)).toList(),
        preferredQuality);
    if (index != null) selectedStartupStream = matchingStartup[index];
  }
  final startupStream = selectedStartupStream;

  void addProgressive() {
    final reservedDash = startupStream == null
        ? 0
        : instanceManifest == null
            ? 1
            : 2;
    final accepted = streams
        .where((stream) => !seen.contains(_sourceKey(stream.url)))
        .take(_maxPlaybackSources - sources.length - reservedDash)
        .toList();
    if (startupStream != null && !accepted.contains(startupStream)) {
      accepted.removeLast();
      accepted.add(startupStream);
    }
    final resolutions = <String, String>{};
    for (final stream in accepted) {
      resolutions.putIfAbsent(stream.resolution, () => stream.url);
    }
    // Change playback priority without reordering the quality menu.
    final matching = accepted.where(matchingStreams.contains).toList();
    final qualityChoices = matching.isEmpty ? accepted : matching;
    final qualityIndex = preferredVideoQualityIndex(
        qualityChoices.map((s) => videoQualityHeight(s.resolution)).toList(),
        preferredQuality);
    final preferred = startupStream != null
        ? accepted.indexOf(startupStream)
        : (qualityIndex == null
            ? 0
            : accepted.indexOf(qualityChoices[qualityIndex]));
    if (preferred > 0) {
      accepted.insert(0, accepted.removeAt(preferred));
    }
    for (final (index, stream) in accepted.indexed) {
      final sourceResolutions = resolutions[stream.resolution] == stream.url
          ? resolutions
          : {...resolutions, stream.resolution: stream.url};
      add(stream.url, BetterPlayerVideoFormat.other,
          resolutions: sourceResolutions);
      if (index == 0 && startupStream != null) addDash();
    }
  }

  if (preferDash && startupStream == null) addDash();
  if (hls != null && preferDashBeforeHls) add(hls, BetterPlayerVideoFormat.hls);
  addProgressive();
  if (!preferDash) addDash();
  if (sources.isEmpty && crossProfileIsCurrent == null) {
    final fallback = fallbackWatchDashManifest(video, server,
        onBlockedMediaOrigin: onBlockedMediaOrigin);
    if (fallback != null) {
      add(fallback.baseUrl, BetterPlayerVideoFormat.dash,
          inlineManifest: fallback.content);
    }
  }
  if (indexedManifest != null &&
      sources.firstOrNull?.inlineDashManifest != null) {
    // The generic DASH and HLS routes can pick another companion. Try a
    // combined stream from the selected metadata before those fallbacks.
    final index = sources.indexWhere((source) =>
        source.videoFormat == BetterPlayerVideoFormat.other &&
        streams.any((stream) => stream.isVideo && stream.url == source.url));
    if (index > 1) sources.insert(1, sources.removeAt(index));
  }
  return sources;
}

typedef _WatchSubtitlePlayback = ({
  WatchLocalSubtitleOwner owner,
  int occurrence,
});

class _WatchLocalSubtitleSource extends BetterPlayerSubtitlesSource {
  _WatchLocalSubtitleSource(
    String name,
    Future<String> Function() load, {
    required bool selectedByDefault,
  }) : super(
          type: BetterPlayerSubtitlesSourceType.memory,
          name: name,
          contentLoader: load,
          selectedByDefault: selectedByDefault,
        );
}

/// Only bounded, source-independent phase names are logged. Signed media URLs,
/// grants, profile IDs and recording IDs never enter diagnostics.
void watchPausedStage(String stage, String reason) =>
    log.fine('WATCH_PAUSED_DECODER stage=$stage reason=$reason');

final _confirmedWatchSelections = Expando<WatchPreparedSelection>();
final _selectedWatchSources = Expando<WatchPreparedSelection>();

/// A successful anonymous Watch preview supplies one admitted metadata snapshot.
/// Its optional detached decoder has a separate, shorter native lease. A slow
/// or declined decoder does not make us fetch the same fresh metadata again.
final class WatchPreparedSelection {
  final Video video;
  final BackendPlayback route;
  final bool Function() _consent;
  final Duration Function()? _reusableFor;
  WatchPausedDecoder? _decoder;
  WatchVideoSelection? _selection;
  Object? _sourceId;
  bool _metadataUsed = false;
  bool _committed = false;
  bool _closed = false;
  final _age = Stopwatch()..start();
  Stopwatch? _confirmedAge;

  static const lifetime = watchPreviewMetadataLifetime;
  static const handoffLifetime = Duration(seconds: 4);

  WatchPreparedSelection(this.video, this.route, this._consent,
      {Duration Function()? reusableFor})
      : _reusableFor = reusableFor;

  Duration get remainingLifetime {
    var left = lifetime - _age.elapsed;
    final reusable = _reusableFor?.call();
    if (reusable != null && reusable < left) left = reusable;
    final confirmedAge = _confirmedAge;
    if (confirmedAge != null) {
      final handoff = handoffLifetime - confirmedAge.elapsed;
      if (handoff < left) left = handoff;
    }
    return left.isNegative ? Duration.zero : left;
  }

  bool get isCurrent =>
      !_closed &&
      remainingLifetime > Duration.zero &&
      _consent() &&
      video.canRoutePublicly &&
      video.playbackConnection?.server == route.server &&
      route.isAdmitted(db);

  bool get decoderReady => _decoder?.isReady == true;

  void attachDecoder(WatchPausedDecoder decoder) {
    if (!isCurrent || _decoder != null) {
      unawaited(decoder.close());
      return;
    }
    _decoder = decoder;
  }

  bool confirm(WatchVideoSelection selection) {
    if (!isCurrent || !selection.publicContent || _selection != null) {
      watchPausedStage('confirm', 'metadataDeclined');
      return false;
    }
    _selection = selection;
    _confirmedAge = Stopwatch()..start();
    _confirmedWatchSelections[selection] = this;
    watchPausedStage('confirm', decoderReady ? 'decoderReady' : 'metadataOnly');
    return true;
  }

  static Video? metadataFor(
      WatchVideoSelection? selection, String videoId, BackendPlayback request) {
    final preview =
        selection == null ? null : _confirmedWatchSelections[selection];
    if (preview == null) return null;
    final previousRoute = preview.route.activityRoute;
    final selectedRoute = request.activityRoute;
    if (!preview.isCurrent ||
        preview._metadataUsed ||
        preview.video.videoId != videoId ||
        preview.route.server != request.server ||
        (previousRoute == null) != (selectedRoute == null) ||
        (previousRoute != null &&
            selectedRoute != null &&
            !previousRoute.sameDestinations(selectedRoute)) ||
        request.isInstanceFallback ||
        request.manualSelection ||
        !request.isAdmitted(db)) {
      watchPausedStage('metadataTake', 'routeOrOfferChanged');
      preview.close();
      return null;
    }
    preview._metadataUsed = true;
    watchPausedStage('metadataTake', 'accepted');
    return preview.video;
  }

  static void bindSelection(WatchVideoSelection? selection, Video video) {
    final preview =
        selection == null ? null : _confirmedWatchSelections[selection];
    if (preview == null) return;
    final id = video.playbackSourceId;
    if (!preview.isCurrent ||
        !preview._metadataUsed ||
        video.videoId != preview.video.videoId ||
        !video.canRoutePublicly ||
        id == null ||
        video.playbackConnection?.server != preview.route.server) {
      watchPausedStage('bind', 'routeOrOfferChanged');
      preview.close();
      return;
    }
    preview._sourceId = id;
    _selectedWatchSources[id] = preview;
    watchPausedStage('bind', 'accepted');
  }

  static WatchPausedDecoder? _decoderForVideo(Video video) {
    final sourceId = video.playbackSourceId;
    final preview = sourceId == null ? null : _selectedWatchSources[sourceId];
    if (preview == null) return null;
    final decoder = preview._decoder;
    if (!preview.isCurrent || decoder?.isCurrent != true) return null;
    return decoder;
  }

  static void finishSelection(WatchVideoSelection? selection,
      {required bool committed}) {
    final preview =
        selection == null ? null : _confirmedWatchSelections[selection];
    if (preview == null) return;
    if (committed) {
      preview._committed = true;
    } else if (!preview._committed) {
      preview.close();
    }
  }

  void retireDecoder() {
    final decoder = _decoder;
    _decoder = null;
    if (decoder != null) unawaited(decoder.close());
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (_selection case final selection?) {
      _confirmedWatchSelections[selection] = null;
    }
    if (_sourceId case final source?) _selectedWatchSources[source] = null;
    retireDecoder();
  }
}

/// Owns one sandboxed, unmounted Watch decoder until a matching tap claims it.
final class WatchPausedDecoder {
  final Video video;
  final BackendPlayback route;
  final BetterPlayerDataSource _source;
  final int? _quality;
  final bool Function() _consent;
  final BetterPlayerController _controller;
  final String _grant;
  final PausedMediaDecoderSlot _slot;
  Widget? _overlay;
  bool _closed = false;
  bool _ready = false;

  WatchPausedDecoder._(this.video, this.route, this._source, this._quality,
      this._consent, this._controller, this._grant, this._slot);

  String? get _cacheSession => _source.playbackCache?['sessionId'] as String?;
  bool get isCurrent => !_closed && _consent() && route.isAdmitted(db);
  bool get isReady => _ready && isCurrent;

  static Future<WatchPausedDecoder?> prepare(
      Video video, PlayerCubit player, SettingsCubit settings,
      {required bool Function() isCurrent,
      required bool Function() consent,
      required void Function(WatchPausedDecoder) onAllocated}) async {
    final route = video.playbackConnection;
    if (route == null || !isCurrent()) {
      watchPausedStage('source', 'routeChanged');
      return null;
    }
    final prefs = settings.state;
    final quality = prefs.rememberVideoQuality ? prefs.lastVideoQuality : null;
    final source = _buildPlaybackDataSources(video, route.server,
            preferDash: prefs.useDash,
            preferProgressiveStartup: false,
            preferredQuality: quality,
            preferredAudioTrack: player.watchAudioPreferenceFor(video)?.trackId,
            lastSubtitle: prefs.rememberSubtitles ? prefs.lastSubtitles : null)
        .firstOrNull;
    final cache = source?.playbackCache;
    if (source == null || cache == null) {
      watchPausedStage(
          'source', source == null ? 'noSource' : 'noCacheIdentity');
      return null;
    }
    final admission = watchPausedSourceAdmission(video, source, route.server);
    watchPausedStage('source', admission.reason);
    if (admission.uris.isEmpty) return null;
    final mediaUris = admission.uris;
    final slot = PausedMediaDecoderSlot.tryAcquire();
    if (slot == null) {
      watchPausedStage('grant', 'decoderSlotBusy');
      return null;
    }
    String? grant;
    WatchPausedDecoder? preview;
    var ready = false;
    try {
      watchPausedStage('grant', 'requested');
      grant = await PlaybackCache.beginPausedPlayback(
          uri: source.url,
          playbackCache: cache,
          music: false,
          mediaCompanions: source.mediaCompanions,
          mediaUris: mediaUris);
      if (grant == null || !isCurrent()) {
        watchPausedStage('grant', grant == null ? 'declined' : 'routeChanged');
        return null;
      }
      watchPausedStage('grant', 'accepted');
      WatchPausedDecoder? binding;
      final controller = BetterPlayerController(_watchControllerConfiguration(
          settings,
          Builder(
              builder: (_) => binding?._overlay ?? const SizedBox.shrink())));
      preview = binding = WatchPausedDecoder._(
          video, route, source, quality, consent, controller, grant, slot);
      onAllocated(preview);
      if (!preview.isCurrent || !isCurrent()) return null;
      watchPausedStage('prepare', 'dispatched');
      final initialized = await controller.preparePausedSource(source,
          grant: grant,
          initialDashHeight: _watchPreviewDashHeight(source, quality),
          onStage: watchPausedStage);
      ready = initialized && isCurrent() && preview.isCurrent;
      if (!ready) {
        watchPausedStage('prepare', initialized ? 'routeChanged' : 'notReady');
        return null;
      }
      preview._ready = true;
      log.info('WATCH_PAUSED_DECODER ready');
      return preview;
    } catch (_) {
      watchPausedStage('prepare', 'failed');
      return null;
    } finally {
      if (!ready) {
        if (preview != null) {
          await preview.close();
        } else {
          try {
            if (grant != null) await PlaybackCache.cancelPausedPlayback(grant);
          } finally {
            slot.release();
          }
        }
      }
    }
  }

  Future<BetterPlayerController?> _adopt(BetterPlayerDataSource source,
      {required int? quality,
      required bool Function() canAdopt,
      required Widget overlay}) async {
    bool current() => isCurrent && canAdopt();
    try {
      if (!isReady) {
        watchPausedStage('adopt', 'notReadyAtSelection');
        return null;
      }
      if (!current() ||
          _quality != quality ||
          _source.type != source.type ||
          _source.url != source.url ||
          _source.videoFormat != source.videoFormat ||
          _source.inlineDashManifest != source.inlineDashManifest ||
          _cacheSession != source.playbackCache?['sessionId'] ||
          !mapEquals(_source.headers, source.headers)) {
        watchPausedStage('adopt', 'sourceOrIntentChanged');
        return null;
      }
      if (!await _controller.adoptPausedSource(source,
              grant: _grant,
              initialDashHeight: _watchPreviewDashHeight(source, quality),
              canAdopt: current,
              onStage: watchPausedStage) ||
          !current()) {
        watchPausedStage('adopt', 'nativeOrRouteDeclined');
        return null;
      }
      _overlay = overlay;
      _closed = true;
      _slot.release();
      log.info('WATCH_PAUSED_DECODER adopted');
      return _controller;
    } catch (_) {
      watchPausedStage('adopt', 'failed');
      return null;
    } finally {
      await close();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await PlaybackCache.cancelPausedPlayback(_grant);
    } catch (_) {
      // The native grant also retires on expiry and proxy changes.
    } finally {
      _controller.dispose(forceDispose: true);
      _slot.release();
    }
  }
}

int? _watchPreviewDashHeight(BetterPlayerDataSource source, int? quality) =>
    source.videoFormat == BetterPlayerVideoFormat.dash ? quality ?? 0 : null;

/// Inspect the normal first Watch source. A speculative player only follows
/// exact instance-proxied media resources declared by this source. An external
/// companion, unresolved adaptive manifest or malformed resource stays on the
/// ordinary selected playback path; native admission remains authoritative.
@visibleForTesting
({Set<String> uris, String reason}) watchPausedSourceAdmission(
    Video video, BetterPlayerDataSource source, Server server) {
  bool sameInstance(String value) =>
      validatedMediaUrl(value, server) != null &&
      Uri.parse(value).scheme == 'https' &&
      !Uri.parse(value).hasFragment;
  if (!sameInstance(source.url)) return (uris: {}, reason: 'foreignSource');
  final Set<String> uris;
  final String reason;
  if (source.inlineDashManifest case final manifest?) {
    try {
      uris = XmlDocument.parse(manifest)
          .findAllElements('BaseURL')
          .map((element) => element.innerText)
          .toSet();
    } on XmlException {
      return (uris: {}, reason: 'invalidIndexedManifest');
    }
    if (uris.isEmpty || uris.length > 64) {
      return (uris: {}, reason: 'invalidResourceCount');
    }
    reason = 'indexedDash';
  } else if (source.videoFormat == BetterPlayerVideoFormat.other &&
      (video.formatStreams ?? const []).any((format) =>
          format.type.toLowerCase().startsWith('video/mp4') &&
          proxiedPlaybackMediaUrl(format.url, server) == source.url)) {
    uris = {source.url};
    reason = 'progressiveMp4';
  } else {
    return (uris: {}, reason: 'unsupportedFirstSource');
  }
  if (!uris.every(sameInstance)) {
    return (uris: {}, reason: 'foreignMediaResource');
  }
  final cacheResources = source.playbackCache?['resources'];
  if (cacheResources is! List) return (uris: {}, reason: 'noCacheResources');
  final known = <String>{
    for (final value in cacheResources)
      if (value case {'url': final String url, 'manifest': false}) url,
  };
  if (!known.containsAll(uris)) {
    return (uris: {}, reason: 'unknownMediaResource');
  }
  return (uris: uris, reason: reason);
}

BetterPlayerConfiguration _watchControllerConfiguration(
        SettingsCubit settings, Widget overlay) =>
    BetterPlayerConfiguration(
        overlay: overlay,
        deviceOrientationsOnFullScreen: const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
          DeviceOrientation.portraitDown,
          DeviceOrientation.portraitUp,
        ],
        deviceOrientationsAfterFullScreen: const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
          DeviceOrientation.portraitDown,
          DeviceOrientation.portraitUp,
        ],
        handleLifecycle: false,
        expandToFill: false,
        autoPlay: false,
        allowedScreenSleep: false,
        fit: BoxFit.contain,
        subtitlesConfiguration: BetterPlayerSubtitlesConfiguration(
            backgroundColor: settings.state.subtitlesBackground
                ? Colors.black.withValues(alpha: 0.8)
                : Colors.transparent,
            fontSize: settings.state.subtitleSize,
            outlineEnabled: true,
            outlineColor: Colors.black,
            outlineSize: 1),
        controlsConfiguration:
            const BetterPlayerControlsConfiguration(showControls: false));

class VideoPlayerCubit extends MediaPlayerCubit<VideoPlayerState> {
  BetterPlayerController? videoController;
  final SettingsCubit settings;
  List<BetterPlayerDataSource> _playbackSources = const [];
  bool _downloadReuseFailed = false;
  ({
    BackendPlayback route,
    String? queueId,
    IDbClient database
  })? _playbackOwner;
  Server? get _playbackServer => _playbackOwner?.route.server;
  bool Function()? _sourceContinuationIsCurrent;
  bool Function()? _instanceConnectionIsCurrent;
  ({Video previous, Video alternate})? _pendingInstanceFallback;
  String? _playbackVideoId;
  int _playbackSourceIndex = 0;
  bool _playbackInitialized = false;
  bool _terminalErrorSent = false;
  bool _sourceFailurePending = false;
  int _playbackGeneration = 0;
  Future<void>? _controllerSetup;
  ({int generation, int sourceIndex})? _controllerSetupAttempt;
  Completer<void> _setupCancellation = Completer<void>();
  Function(BetterPlayerEvent)? _videoListener;
  StreamSubscription<Duration>? _nativePositionSubscription;
  Duration _playbackStartAt = Duration.zero;
  Duration? _pendingSeek;
  int _seekRevision = 0;
  bool _waitingForInitialSeek = false;
  bool _sourceBackendRetryable = false;
  InvidiousServiceError? _lastMediaHttpFailure;
  bool? _nativeStartupTransportFailure;
  bool _networkTransportFailure = false;
  bool _sourceInstanceRetryable = false;
  bool _instanceFallbackDisqualified = false;
  bool _decoderOutcomeRecorded = false;
  bool _sourceMediaOriginBlocked = false;
  bool _indexedMediaOriginBlocked = false;
  bool _backendRecoveryPending = false;
  bool _recoveringInitializedPlayback = false;
  bool _playbackOffline = false;
  bool _requestedPlaying = true;
  double _playbackSpeed = 1;
  double? _pendingPlaybackSpeed;
  int _speedSelectionRevision = 0;
  Future<void>? _initialSpeedApplication;
  VoidCallback? _endSpeedBoost;
  VoidCallback? _cancelRewindHold;
  bool _nativeRewindActive = false;
  int _playbackPitchSemitones = 0;
  String? _qualityVideoId;
  int? _videoQuality;
  Video? _qualityMetadata;
  Future<bool>? _qualityPreparation;
  Map<String, BetterPlayerDataSource> _onlineQualitySources = const {};
  List<BetterPlayerDataSource> _qualityDashSources = const [];
  ({BetterPlayerDataSource source, List<int> heights})? _nativeDashQuality;
  BetterPlayerDataSource? _savedQualitySource;
  VoidCallback? _qualityFailureFeedback;
  bool _qualityRollbackRefusedNetwork = false;
  BetterPlayerSubtitlesSource? _failedSubtitle;
  ({
    BetterPlayerDataSource source,
    List<BetterPlayerAsmsAudioTrack> tracks
  })? _discoveredAudio;
  final watchAudioDiscoveryRevision = ValueNotifier<int>(0);
  int? _audioSourceTrialGeneration;
  bool _audioSourceTrialFailed = false;
  BetterPlayerAsmsAudioTrack? _audioSourceTrialTarget;

  bool get _audioSourceTrialActive =>
      _audioSourceTrialGeneration == _playbackGeneration;
  final _localSubtitles = const WatchLocalSubtitles();
  _WatchSubtitlePlayback? _localSubtitlePlayback;
  _WatchSubtitlePlayback? _mountedLocalSubtitlePlayback;
  _WatchLocalSubtitleSource? _localSubtitleSource;
  bool _localSubtitleSelected = false;
  bool _changingLocalSubtitle = false;
  bool _clearingLocalSubtitle = false;
  late final StreamSubscription<double> _subtitleSizeSubscription;
  ({
    String videoId,
    int generation,
    String profileId,
    int routeRevision
  })? _subtitleTimingPlayback;
  Future<void> _subtitleTimingUpdate = Future<void>.value();

  static const subtitleTimingStep = Duration(milliseconds: 100);
  static const subtitleTimingLimit = Duration(seconds: 10);

  bool get _shouldPlay =>
      !_audioSourceTrialActive &&
      _requestedPlaying &&
      player.shouldStartPlayback;

  bool get isOnionPlayback =>
      _playbackServer != null &&
      TorBrowser.isOnionAddress(Uri.parse(_playbackServer!.url));

  bool get _canStartNerdVpnProgressive {
    final server = _playbackServer;
    return !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        !isTv &&
        !settings.state.hasDashPreference &&
        server != null &&
        NerdVpnAccess.supports(server) &&
        !isNerdVpnOnionUrl(server.url);
  }

  VideoPlayerCubit(super.initialState, super.player, this.settings) {
    player.desktopVolume.addListener(_refreshDesktopVolume);
    _subtitleSizeSubscription = settings.stream
        .map((state) => state.subtitleSize)
        .distinct()
        .listen((size) => videoController?.setSubtitleFontSize(size));
    PlaybackInstanceFallback.revision.addListener(_revalidateBackupConsent);
    onInit();
    player.registerWatchPositionReader(_watchPositionReader);
  }

  late final _watchPositionReader = _readWatchPosition;

  Future<Duration?> _readWatchPosition() async {
    final native = videoController?.videoPlayerController;
    if (native == null || _playbackOffline || state.video?.liveNow == true) {
      return null;
    }
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    final revision = _seekRevision;
    final playing = _requestedPlaying;
    bool current() {
      final value = native.value;
      return _isCurrentAttempt(generation, sourceIndex) &&
          identical(videoController?.videoPlayerController, native) &&
          _playbackOwner?.queueId == player.state.currentQueueId &&
          revision == _seekRevision &&
          _playbackInitialized &&
          !_terminalErrorSent &&
          !_backendRecoveryPending &&
          !_waitingForInitialSeek &&
          _pendingSeek == null &&
          _cancelRewindHold == null &&
          !_audioSourceTrialActive &&
          !player.playbackInterrupted &&
          _requestedPlaying == playing &&
          player.requestedPlaying == playing &&
          player.state.isPlaying == playing &&
          (!playing || player.shouldStartPlayback) &&
          value.isPlaying == playing &&
          !value.hasError &&
          !value.isBuffering &&
          !value.isLiveStream &&
          (value.duration ?? Duration.zero) > Duration.zero;
    }

    if (!current()) return null;
    try {
      final position = await native.position;
      return current() ? position : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Widget _watchOverlay() => isTv
      ? SubtitleFailureOverlay(
          player: this,
          autofocus: true,
          child: TvPlayerControls(videoPlayer: this))
      : PlayerControls(mediaPlayerCubit: this);

  void onInit() {
    log.fine("Ready, playing video");
    playVideo(state.offlineVideo != null, startAt: state.startAt);
  }

  @override
  Future<void> close() async {
    player.desktopVolume.removeListener(_refreshDesktopVolume);
    player.unregisterWatchPositionReader(_watchPositionReader);
    // Retire native callbacks before awaiting teardown. A new Watch decoder
    // can mount for the same queue occurrence after a quick mode round trip.
    _nextPlaybackGeneration();
    PlaybackInstanceFallback.revision.removeListener(_revalidateBackupConsent);
    await _subtitleSizeSubscription.cancel();
    await stopForProxyChange();
    watchAudioDiscoveryRevision.dispose();
    await super.close();
  }

  void _revalidateBackupConsent() {
    if (isClosed || !_isCrossProfileFallback(_playbackOwner?.route)) return;
    try {
      if (_instanceConnectionIsCurrent?.call() == true) return;
    } catch (_) {
      // An unavailable destination profile cannot confirm sharing.
    }
    _emitTerminalPlaybackError(pauseDecoder: false);
    unawaited(_stopDecoder(detachImmediately: true).catchError((Object error) {
      // Teardown always detaches the controller, even if native pause fails.
      log.fine('Could not pause revoked backup (${error.runtimeType})');
    }));
  }

  @override
  Future<void> stopForProxyChange() => _stopDecoder();

  Future<void> _stopDecoder({bool detachImmediately = false}) async {
    _cancelRewindHold?.call();
    _localSubtitlePlayback = null;
    _localSubtitleSource = null;
    _localSubtitleSelected = false;
    dismissSubtitleFailure();
    _nextPlaybackGeneration();
    _clearDiscoveredAudio();
    _subtitleTimingPlayback = null;
    _clearQualityPreparation();
    _playbackSources = const [];
    _playbackOwner = null;
    _sourceContinuationIsCurrent = null;
    _instanceConnectionIsCurrent = null;
    _pendingInstanceFallback = null;
    _playbackVideoId = null;
    _backendRecoveryPending = false;
    _requestedPlaying = false;
    _controllerSetup = null;
    _controllerSetupAttempt = null;
    final controller = videoController;
    try {
      // BetterPlayer disposal is synchronous but native pause is asynchronous.
      // Wait for silence before another person's account can become active.
      final pause = controller?.videoPlayerController?.pause();
      if (detachImmediately && controller != null) disposeControllers();
      await pause;
    } finally {
      if (identical(videoController, controller)) disposeControllers();
    }
  }

  @override
  void disposeControllers() {
    videoController?.videoPlayerController?.cancelPendingStartupPlay();
    _cancelRewindHold?.call();
    _mountedLocalSubtitlePlayback = null;
    unawaited(_nativePositionSubscription?.cancel());
    _nativePositionSubscription = null;
    _endSpeedBoost?.call();
    unawaited(setPlaybackScreenAwake(false));
    log.fine("Disposing video controller");
    final newState = state.copyWith();
    videoController?.exitFullScreen();
    if (_videoListener != null) {
      videoController?.removeEventsListener(_videoListener!);
      _videoListener = null;
    }
    videoController?.dispose();
    videoController = null;
    _subtitleTimingPlayback = null;
    if (!isClosed) {
      emit(newState);
    }
  }

  void forwardEvent(BetterPlayerEvent event) {
    MediaEventType? type;
    MediaState mediaState = MediaState.playing;

    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.setPitch:
        final semitones = semitonesForPitchFactor(event.parameters?['pitch']);
        if (semitones != null) {
          player.setEvent(MediaEvent<int>(
              state: MediaState.ready,
              type: MediaEventType.pitchChanged,
              value: semitones));
        }
        return;
      case BetterPlayerEventType.setSpeed:
        player.setEvent(MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.speedChanged,
            value: event.parameters?['speed']));
        return;
      case BetterPlayerEventType.pause:
        type = MediaEventType.pause;
        break;
      case BetterPlayerEventType.play:
        type = MediaEventType.play;
        break;

      case BetterPlayerEventType.progress:
      case BetterPlayerEventType.seekTo:
        final value = videoController?.videoPlayerController?.value;
        final buffering = value?.isBuffering == true;
        if (event.betterPlayerEventType == BetterPlayerEventType.progress) {
          if (!_isCurrentAttempt(_playbackGeneration, _playbackSourceIndex) ||
              _terminalErrorSent ||
              _backendRecoveryPending ||
              _cancelRewindHold != null ||
              buffering ||
              !sampleProgress()) {
            return;
          }
        }
        // A seek must update the controls even between progress samples.
        player.setEvent(MediaEvent(
            state: buffering ? MediaState.buffering : MediaState.playing,
            type: MediaEventType.progress,
            value: value?.position ?? Duration.zero));
        return;
      case BetterPlayerEventType.bufferingEnd:
        mediaState = MediaState.playing;
        break;
      case BetterPlayerEventType.bufferingStart:
        mediaState = MediaState.buffering;
        break;
      case BetterPlayerEventType.setupDataSource:
        mediaState = MediaState.loading;
        break;
      case BetterPlayerEventType.initialized:
        player.setEvent(MediaEvent<int>(
            state: MediaState.ready,
            type: MediaEventType.pitchChanged,
            value: getPitchSemitones()));
        if (_initialSpeedApplication == null) {
          super.setSpeed(getSpeed());
        }
        player.setEvent(MediaEvent<double>(
            state: MediaState.ready,
            type: MediaEventType.aspectRatioChanged,
            value: getAspectRatio()));
        mediaState = MediaState.ready;
        break;
      case BetterPlayerEventType.finished:
        mediaState = MediaState.completed;
        break;
      case BetterPlayerEventType.exception:
        mediaState = MediaState.error;
        break;
      default:
        // Control visibility, volume and track changes say nothing about
        // whether the decoder has finished buffering.
        return;
    }

    player.setEvent(MediaEvent(state: mediaState, type: type));
  }

  void onVideoListener(BetterPlayerEvent event) {
    if (isClosed || _backendRecoveryPending || _terminalErrorSent) return;
    if (_cancelRewindHold != null) {
      switch (event.betterPlayerEventType) {
        case BetterPlayerEventType.progress:
        case BetterPlayerEventType.seekTo:
        case BetterPlayerEventType.bufferingStart:
        case BetterPlayerEventType.bufferingEnd:
          // Temporary native pause and seeks do not represent forward playback.
          return;
        case BetterPlayerEventType.play:
        case BetterPlayerEventType.pause:
        case BetterPlayerEventType.finished:
        case BetterPlayerEventType.exception:
          _cancelRewindHold?.call();
        default:
          break;
      }
    }
    if (event.betterPlayerEventType ==
        BetterPlayerEventType.subtitleLoadFailed) {
      final source =
          event.parameters?['source'] as BetterPlayerSubtitlesSource?;
      if (source is _WatchLocalSubtitleSource &&
          !identical(source, _localSubtitleSource)) {
        return;
      }
      _failedSubtitle = source;
      emit(state.copyWith(subtitleFailed: _failedSubtitle != null));
      return;
    }
    if (event.betterPlayerEventType == BetterPlayerEventType.progress ||
        event.betterPlayerEventType == BetterPlayerEventType.seekTo) {
      if (!_playbackInitialized) return;
      // Initialization can report zero before the resume seek has finished.
      if (_waitingForInitialSeek) {
        if (event.betterPlayerEventType != BetterPlayerEventType.seekTo ||
            event.parameters?['duration'] is! Duration) {
          return;
        }
        _waitingForInitialSeek = false;
      }
    }
    if (event.betterPlayerEventType == BetterPlayerEventType.exception) {
      if (_audioSourceTrialActive) {
        _audioSourceTrialFailed = true;
        return;
      }
      if (_backendRecoveryPending || _terminalErrorSent) return;
      if (event.parameters?['nadekoMediaRefused'] == true &&
          _reportNadekoMediaRefusal()) {
        return;
      }
      if (event.parameters?['nerdVpnRateLimited'] == true) {
        _reportNativeRefusal(429);
        return;
      }
      if (event.parameters?['mediaOriginBlocked'] != true &&
          _reportNativeRefusal(event.parameters?['refusalStatus'])) {
        return;
      }
      _lastMediaHttpFailure =
          _nativeHttpFailure(event.parameters?['httpStatus']);
      final retryable = event.parameters?['backendRetryable'] == true;
      _networkTransportFailure =
          event.parameters?['networkTransportFailure'] == true;
      final instanceRetryable =
          retryable || event.parameters?['instanceRetryable'] == true;
      _instanceFallbackDisqualified |=
          event.parameters?['instanceRetryDisallowed'] == true;
      _sourceMediaOriginBlocked |=
          event.parameters?['mediaOriginBlocked'] == true;
      if (_playbackSourceIndex < _playbackSources.length &&
          _playbackSources[_playbackSourceIndex].playbackCache?['download']
              is Map) {
        _downloadReuseFailed = true;
        if (_qualityRollbackRefusedNetwork) {
          _emitTerminalPlaybackError();
          return;
        }
      }
      _sourceBackendRetryable = _playbackInitialized
          ? retryable
          : _sourceBackendRetryable || retryable;
      if (!_playbackInitialized) {
        _nativeStartupTransportFailure = retryable;
        _sourceInstanceRetryable |= instanceRetryable;
      } else {
        _sourceInstanceRetryable = instanceRetryable;
      }
      if (_playbackInitialized) {
        final generation = _playbackGeneration;
        final sourceIndex = _playbackSourceIndex;
        if (_networkTransportFailure && !_usingSavedRendition) {
          unawaited(_recoverFromNetworkHandoff(generation, sourceIndex)
              .then((handled) {
            if (!handled && _isCurrentAttempt(generation, sourceIndex)) {
              _handleInitializedSourceFailure(retryable, instanceRetryable);
            }
          }));
        } else {
          _handleInitializedSourceFailure(retryable, instanceRetryable);
        }
      } else {
        _requestSourceFailure();
      }
      return;
    }
    if (!_audioSourceTrialActive &&
        !_backendRecoveryPending &&
        _controllerSetupAttempt == null) {
      if (event.betterPlayerEventType == BetterPlayerEventType.play) {
        _requestedPlaying = true;
      } else if (event.betterPlayerEventType == BetterPlayerEventType.pause) {
        _requestedPlaying = false;
      }
    }
    if (event.betterPlayerEventType == BetterPlayerEventType.initialized) {
      _playbackInitialized = true;
      _sourceFailurePending = false;
      _sourceBackendRetryable = false;
      _sourceMediaOriginBlocked = false;
      _indexedMediaOriginBlocked = false;
      final controller = videoController;
      final decoder = controller?.videoPlayerController;
      if (controller != null && decoder != null) {
        // An unseekable source cannot acknowledge a saved resume position.
        if ((decoder.value.duration ?? Duration.zero) <= Duration.zero) {
          _waitingForInitialSeek = false;
        }
        // Media3 starts at unit speed and pitch. On reuse Dart resets speed
        // independently of the native player, so always restore both then.
        final android =
            !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
        final freshVod = android &&
            !_playbackOffline &&
            decoder.isFirstSource &&
            controller.betterPlayerDataSource?.type ==
                BetterPlayerDataSourceType.network &&
            state.video?.liveNow != true;
        if (!freshVod ||
            _pendingPlaybackSpeed != null ||
            _playbackSpeed != 1 ||
            decoder.value.speed != 1) {
          _initialSpeedApplication = _restorePlaybackSpeed(controller);
        }
        if (android &&
            (!freshVod ||
                _playbackPitchSemitones != 0 ||
                decoder.value.pitch != 1)) {
          decoder.setPitch(pitchFactorForSemitones(_playbackPitchSemitones));
        }
      }
    }

    final nativeValue = videoController?.videoPlayerController?.value;
    // An older native request can complete after a newer choice or mode switch.
    if (event.betterPlayerEventType == BetterPlayerEventType.setSpeed &&
            (player.state.isAudio ||
                nativeValue?.speed != event.parameters?['speed']) ||
        event.betterPlayerEventType == BetterPlayerEventType.setPitch &&
            (player.state.isAudio ||
                nativeValue?.pitch != event.parameters?['pitch'])) {
      return;
    }
    final video = state.video;
    if (video != null && nativeValue != null) {
      if (_playbackInitialized &&
          !nativeValue.isPlaying &&
          !nativeValue.isBuffering &&
          (event.betterPlayerEventType == BetterPlayerEventType.pause ||
              event.betterPlayerEventType ==
                  BetterPlayerEventType.bufferingEnd ||
              event.betterPlayerEventType == BetterPlayerEventType.progress)) {
        player.reportBackendPlaybackReady(video.videoId, video.backendPlayback,
            playing: false);
        player.reportPlaybackRecoveryReady(video, playing: false);
      }
      if (event.betterPlayerEventType == BetterPlayerEventType.progress) {
        player.reportBackendPlaybackProgress(
            video.videoId, video.backendPlayback, nativeValue.position,
            playing: nativeValue.isPlaying && !nativeValue.isBuffering);
        player.reportPlaybackRecoveryProgress(video, nativeValue.position,
            playing: nativeValue.isPlaying && !nativeValue.isBuffering);
      } else if (event.betterPlayerEventType == BetterPlayerEventType.seekTo) {
        player.reportBackendPlaybackProgress(
            video.videoId, video.backendPlayback, nativeValue.position,
            playing: false);
        player.reportPlaybackRecoveryProgress(video, nativeValue.position,
            playing: false);
      }
    }
    forwardEvent(event);

    switch (event.betterPlayerEventType) {
      case BetterPlayerEventType.bufferingUpdate:
        final List<DurationRange> ranges = event.parameters?['buffered'] ?? [];
        final buffered = ranges.fold(Duration.zero,
            (latest, range) => range.end > latest ? range.end : latest);
        if (!sampleBuffer(
            buffered, videoController?.videoPlayerController?.value.duration)) {
          return;
        }
        emit(state.copyWith(bufferPosition: buffered));
        player.setEvent(MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.bufferChanged,
            value: buffered));
        break;

      case BetterPlayerEventType.changedAudioTrack:
        final source = videoController?.betterPlayerDataSource;
        if (!_switchingWatchAudioTrack &&
            _controllerSetupAttempt == null &&
            video != null &&
            source != null &&
            player.watchManifestFor(video)?.url == source.url) {
          _rememberManifestAudio(video, source);
        }
        break;
      case BetterPlayerEventType.changedSubtitles:
        dismissSubtitleFailure();
        final source = videoController?.betterPlayerSubtitlesSource;
        _localSubtitleSelected = source is _WatchLocalSubtitleSource;
        if (!_localSubtitleSelected && !_clearingLocalSubtitle) {
          settings.setLastSubtitle(source?.name ?? '');
        }
        break;
      case BetterPlayerEventType.setupDataSource:
        dismissSubtitleFailure();
        break;
      case BetterPlayerEventType.setPitch:
        final semitones = semitonesForPitchFactor(event.parameters?['pitch']);
        if (semitones != null && semitones != _playbackPitchSemitones) {
          _playbackPitchSemitones = semitones;
          player.rememberPlaybackTuning(state.video ?? state.offlineVideo,
              pitch: semitones);
        }
        break;
      case BetterPlayerEventType.setSpeed:
        final speed = event.parameters?['speed'];
        if (speed is num &&
            speed.isFinite &&
            speed > 0 &&
            speed != _playbackSpeed) {
          _playbackSpeed = speed.toDouble();
          player.rememberPlaybackTuning(state.video ?? state.offlineVideo,
              speed: _playbackSpeed);
        }
        break;
      default:
        break;
    }
  }

  void _listenForPlaybackEvents(int generation, int positionGeneration) {
    resetPlaybackSamples();
    if (_videoListener != null) {
      videoController?.removeEventsListener(_videoListener!);
    }
    final sourceIndex = _playbackSourceIndex;
    final occurrence = player.state.currentQueueId;
    _videoListener = (event) {
      if (_isCurrentAttempt(generation, sourceIndex)) {
        if (event.betterPlayerEventType == BetterPlayerEventType.initialized &&
            occurrence != null) {
          final value = videoController?.videoPlayerController?.value;
          final duration = value?.duration;
          // A live DVR window is not the video's total length.
          final liveWindow = value?.isLiveStream == true &&
              duration != null &&
              duration > Duration.zero;
          player.reportVideoDecoderDuration(
              occurrence, positionGeneration, liveWindow ? null : duration);
        }
        onVideoListener(event);
      }
    };
    videoController?.addEventsListener(_videoListener!);
  }

  String? _selectedResolution(BetterPlayerDataSource source) =>
      source.resolutions?.entries
          .where((entry) => entry.value == source.url)
          .firstOrNull
          ?.key;

  static InvidiousServiceError? _nativeHttpFailure(Object? status) =>
      status is int && status >= 400 && status < 600
          ? InvidiousServiceError('HTTP $status', statusCode: status)
          : null;

  bool _reportNativeRefusal(Object? status) {
    if (status is! int || !const {401, 403, 407, 429, 451}.contains(status)) {
      return false;
    }
    if (!_audioSourceTrialActive &&
        !_usingSavedRendition &&
        _savedQualitySource != null &&
        !_downloadReuseFailed) {
      if (!_backendRecoveryPending) {
        unawaited(_restoreSavedQualitySource(
            _playbackGeneration, _playbackSourceIndex,
            refuseNetwork: true));
      }
      return true;
    }
    _emitTerminalPlaybackError(
        cause: InvidiousServiceError(
            status == 429
                ? 'Too many requests. Try again later.'
                : 'HTTP $status',
            statusCode: status),
        reason: status == 429 ? PlaybackFailureReason.rateLimited : null);
    return true;
  }

  bool _reportNadekoMediaRefusal() {
    final route = _playbackOwner?.route ??
        state.video?.playbackConnection ??
        state.video?.backendPlayback;
    if (_playbackOffline || !isNadekoPlaybackOrigin(route?.server)) {
      return false;
    }
    const reason = PlaybackFailureReason.nadekoMediaRefused;
    _emitTerminalPlaybackError(cause: reason, reason: reason);
    return true;
  }

  void _emitTerminalPlaybackError(
      {bool pauseDecoder = true,
      Object? cause,
      PlaybackFailureReason? reason,
      RecordingFailureStage stage = RecordingFailureStage.video}) {
    if (isClosed ||
        _terminalErrorSent ||
        parentPlaybackGeneration != player.backendPlaybackGeneration) {
      return;
    }
    if (_audioSourceTrialActive) {
      _audioSourceTrialFailed = true;
      return;
    }
    _terminalErrorSent = true;
    _cancelRewindHold?.call();
    final fallback = _pendingInstanceFallback;
    final attempted = fallback?.alternate ?? state.video;
    final route = _playbackOwner?.route ??
        attempted?.playbackConnection ??
        attempted?.backendPlayback;
    final startFailure = !_playbackOffline &&
        !_playbackInitialized &&
        !_recoveringInitializedPlayback;
    final blocked = _sourceMediaOriginBlocked;
    final failure =
        cause ?? reason ?? (_playbackOffline ? null : _lastMediaHttpFailure);
    final failureReason =
        blocked ? PlaybackFailureReason.separateMediaHost : reason;
    final allowWebPlayer = startFailure &&
        stage == RecordingFailureStage.video &&
        cause == null &&
        (blocked
            ? failure == null
            : !_instanceFallbackDisqualified &&
                failure is InvidiousServiceError &&
                isBackendRetryable(failure));
    _pendingInstanceFallback = null;
    if (fallback != null && identical(state.video, fallback.alternate)) {
      emit(state.copyWith(video: fallback.previous));
    }
    if (pauseDecoder && videoController?.betterPlayerDataSource != null) {
      videoController!.pause();
    }
    unawaited(setPlaybackScreenAwake(false));
    // Terminal state suppresses later native callbacks, including Pause.
    // Publish it explicitly so transport controls do not claim playback.
    player.setEvent(const MediaEvent(
        state: MediaState.playing, type: MediaEventType.pause));
    player.setEvent(MediaEvent(
      state: MediaState.error,
      value: route != null &&
              (startFailure ||
                  failure is InvidiousServiceError ||
                  blocked ||
                  (!_playbackOffline && isNadekoPlaybackOrigin(route.server)) ||
                  reason == PlaybackFailureReason.nadekoMediaRefused)
          ? RecordingPlaybackFailure(
              error:
                  blocked ? PlaybackFailureReason.separateMediaHost : failure,
              instance: route.server,
              stage: stage,
              reason: failureReason,
              webPlayerVideoId: allowWebPlayer
                  ? RecordingPlaybackFailure.webPlayerIdFor(attempted)
                  : null,
            )
          : failureReason,
    ));
    if (!pauseDecoder) return;
    final generation = _playbackGeneration;
    void pauseAfterSetup() {
      if (!isClosed &&
          generation == _playbackGeneration &&
          _terminalErrorSent &&
          videoController?.betterPlayerDataSource != null) {
        videoController!.pause();
      }
    }

    _controllerSetup?.then<void>(
      (_) => pauseAfterSetup(),
      onError: (_) => pauseAfterSetup(),
    );
  }

  void _handleInitializedSourceFailure(bool retryable, bool instanceRetryable) {
    if (!_usingSavedRendition &&
        _savedQualitySource != null &&
        !_downloadReuseFailed) {
      unawaited(_restoreSavedQualitySource(
          _playbackGeneration, _playbackSourceIndex));
      return;
    }
    if (!_playbackOffline &&
        _sourceMediaOriginBlocked &&
        !retryable &&
        _playbackSourceIndex + 1 < _playbackSources.length) {
      _continueAfterBlockedMedia();
      return;
    }
    if (_playbackOffline || !instanceRetryable) {
      _emitTerminalPlaybackError();
      return;
    }
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    final recovery = retryable
        ? _recoverPlayback(generation, sourceIndex)
        : _recoverBackend(generation, sourceIndex);
    unawaited(recovery.then((recovered) {
      if (!recovered && _isCurrentAttempt(generation, sourceIndex)) {
        _emitTerminalPlaybackError();
      }
    }));
  }

  /// An actual transport interruption following a default-network change
  /// gets its own same-route attempt before backend recovery or health reports.
  Future<bool> _recoverFromNetworkHandoff(
      int generation, int sourceIndex) async {
    final video = state.video;
    final source = _playbackSources.elementAtOrNull(sourceIndex);
    final controller = videoController;
    if (!_networkTransportFailure ||
        _playbackOffline ||
        video == null ||
        source?.type != BetterPlayerDataSourceType.network ||
        _usingSavedRendition ||
        _playbackOwner == null ||
        _instanceFallbackDisqualified) {
      return false;
    }
    if (!_isCurrentAttempt(generation, sourceIndex) ||
        _backendRecoveryPending) {
      return true;
    }
    final occurrence = player.decoderNetworkPlaybackOccurrence;
    bool active() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(videoController, controller) &&
        player.decoderNetworkPlaybackOccurrence == occurrence;
    final resumeAt = _resumePosition;
    final hadInitialized = _playbackInitialized;
    final pendingFallback = _pendingInstanceFallback;
    _backendRecoveryPending = true;
    player.setEvent(const MediaEvent(state: MediaState.buffering));
    try {
      final recovery = await player.decoderPlaybackNetworkHandoff.recover(
          occurrence: occurrence, transportFailure: true, isCurrent: active);
      if (!active() ||
          recovery == PlaybackNetworkRecovery.stale ||
          recovery == PlaybackNetworkRecovery.inProgress) {
        return true;
      }
      if (recovery == PlaybackNetworkRecovery.unchanged) return false;
      if (recovery == PlaybackNetworkRecovery.offline) {
        _emitTerminalPlaybackError(
            reason: PlaybackFailureReason.networkOffline);
        return true;
      }
      try {
        final replacement = await player.refreshNetworkHandoffPlayback(video,
            isCurrent: active);
        if (!active()) return true;
        emit(state.copyWith(video: replacement));
        _backendRecoveryPending = false;
        await _playVideo(false,
            startAt: _pendingSeek ?? resumeAt,
            preservePlaybackIntent: true,
            recoveringPlayback: hadInitialized,
            instanceFallback: pendingFallback == null
                ? null
                : (previous: pendingFallback.previous, alternate: replacement));
      } catch (error) {
        if (!active()) return true;
        if (error is PlaybackNetworkOffline) {
          _emitTerminalPlaybackError(
              reason: PlaybackFailureReason.networkOffline);
          return true;
        }
        if (!isPlaybackMetadataRetryable(error)) {
          _emitTerminalPlaybackError(
              cause: error,
              stage: RecordingFailureStage.metadata,
              reason: error is InvidiousServiceError && error.statusCode == 429
                  ? PlaybackFailureReason.rateLimited
                  : null);
          return true;
        }
        // A real server failure after the link has stabilized retains
        // the established backend recovery path.
        return false;
      }
      return true;
    } finally {
      if (generation == _playbackGeneration) _backendRecoveryPending = false;
    }
  }

  void _requestSourceFailure() {
    if (_sourceFailurePending) return;
    _sourceFailurePending = true;
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    if (_controllerSetupAttempt ==
        (generation: generation, sourceIndex: sourceIndex)) {
      return;
    }
    Future<void>(() => _handleSourceFailure(generation, sourceIndex));
  }

  void _continueAfterBlockedMedia() {
    final owner = _playbackOwner;
    if (owner == null) return;
    final route = owner.route;
    final database = db;
    _sourceContinuationIsCurrent = () {
      if (player.state.isAudio ||
          player.state.currentQueueId != owner.queueId ||
          !identical(db, database) ||
          database.profileId != route.preferredServer.profileId ||
          NetworkProxy.instance.isChanging) {
        return false;
      }
      return route.isAdmitted(database);
    };
    // Retire callbacks and in-flight seeks from the failed decoder. The
    // existing source list advances once and retains the latest user intent.
    _nextPlaybackGeneration();
    _playbackStartAt = _resumePosition;
    _waitingForInitialSeek = _playbackStartAt > Duration.zero;
    _playbackInitialized = false;
    _sourceBackendRetryable = false;
    _requestSourceFailure();
  }

  bool _isCurrentAttempt(int generation, int sourceIndex) =>
      !isClosed &&
      !player.state.isAudio &&
      parentPlaybackGeneration == player.backendPlaybackGeneration &&
      generation == _playbackGeneration &&
      sourceIndex == _playbackSourceIndex &&
      (_instanceConnectionIsCurrent?.call() ?? true) &&
      (_sourceContinuationIsCurrent?.call() ?? true);

  void _recordDecoderOutcome(int generation, int sourceIndex,
      {required bool success}) {
    final owner = _playbackOwner;
    final source = _playbackSources.elementAtOrNull(sourceIndex);
    if (_audioSourceTrialActive ||
        _decoderOutcomeRecorded ||
        _playbackOffline ||
        _terminalErrorSent ||
        player.state.isAudio ||
        player.state.currentlyPlaying?.videoId != state.video?.videoId ||
        !_isCurrentAttempt(generation, sourceIndex) ||
        owner == null ||
        !identical(db, owner.database) ||
        owner.queueId != player.state.currentQueueId ||
        source == null ||
        source.type != BetterPlayerDataSourceType.network ||
        parseMediaUrl(source.url) == null ||
        source.playbackCache?.containsKey('download') == true ||
        source.playbackCache?.containsKey('cachedMusic') == true) {
      return;
    }
    try {
      if (!owner.route.isAdmitted(owner.database)) {
        return;
      }
      _decoderOutcomeRecorded = true;
      owner.route.recordDecoderOutcome(owner.database, success: success);
    } catch (_) {
      // Recording an optional outcome must not interrupt playback.
    }
  }

  int _nextPlaybackGeneration() {
    final generation = ++_playbackGeneration;
    _setupCancellation.complete();
    _setupCancellation = Completer<void>();
    videoController?.videoPlayerController?.cancelPendingStartupPlay();
    return generation;
  }

  // Both direct API links and frontend redirects can hand Android an
  // unsigned Companion MPD. Only the selected instance can supply its
  // signed player source. Never forward the Companion query or headers.
  BetterPlayerDataSource? _unsignedDashRecovery(
      BetterPlayerDataSource source, Server server) {
    final id = _playbackVideoId;
    if (id == null ||
        source.videoFormat != BetterPlayerVideoFormat.dash ||
        source.inlineDashManifest != null ||
        source.mediaCompanions == null ||
        state.video?.liveNow == true ||
        state.video?.isUpcoming == true) {
      return null;
    }
    final target = Uri.parse(source.url);
    final path = '/api/manifest/dash/id/$id';
    if (!target.path.endsWith(path) ||
        target.queryParameters.containsKey('check') ||
        !allowsMediaCompanion(server, target)) {
      return null;
    }
    final instance = mediaCompanionInstanceAddress(server);
    if (instance == null) return null;
    final url = '$instance$path?local=true';
    return source.copyWith(
        url: url, headers: mediaHeaders(server, url) ?? const {});
  }

  bool _hasPublishedDashFallback(int sourceIndex) {
    final source = _playbackSources[sourceIndex];
    final next = _playbackSources.elementAtOrNull(sourceIndex + 1);
    return source.videoFormat == BetterPlayerVideoFormat.dash &&
        source.inlineDashManifest != null &&
        source.useAsmsAudioTracks == false &&
        next?.url == source.url &&
        next?.videoFormat == BetterPlayerVideoFormat.dash &&
        next?.inlineDashManifest == null;
  }

  Future<void> _handleSourceFailure(int generation, int sourceIndex) async {
    if (!_isCurrentAttempt(generation, sourceIndex) ||
        _playbackInitialized ||
        !_sourceFailurePending) {
      return;
    }
    _sourceFailurePending = false;
    if (_audioSourceTrialActive) {
      _audioSourceTrialFailed = true;
      return;
    }
    if (_networkTransportFailure &&
        await _recoverFromNetworkHandoff(generation, sourceIndex)) {
      return;
    }
    if (!_isCurrentAttempt(generation, sourceIndex)) return;
    final source = _playbackSources[sourceIndex];
    // A decoder or parse failure may fall back to the instance's MPD.
    // A native refusal (including a cooldown) must stop the extra request.
    if (_instanceFallbackDisqualified &&
        source.inlineDashManifest != null &&
        _playbackSources.elementAtOrNull(sourceIndex + 1)?.url == source.url &&
        _playbackServer != null &&
        !isChocolateMooInstance(_playbackServer!)) {
      _emitTerminalPlaybackError();
      return;
    }
    final savedSource = source.playbackCache?['download'] is Map;
    if (_sourceMediaOriginBlocked) {
      // Keep trying admitted representations on this instance. A later
      // transient error cannot override a refusal for cross-instance retry.
      _instanceFallbackDisqualified = true;
    }
    _sourceInstanceRetryable |= _sourceBackendRetryable;
    if (savedSource) {
      _downloadReuseFailed = true;
      _savedQualitySource = null;
      if (_qualityRollbackRefusedNetwork) {
        _emitTerminalPlaybackError();
        return;
      }
    }
    final server = _playbackServer;
    // An indexed source never requested the published MPD.
    if (server != null && !_hasPublishedDashFallback(sourceIndex)) {
      service.dashManifestResolver.invalidate(source.url, server);
    }
    // Only a failed unsigned handoff needs a signed player source. Use a
    // fresh attempt index so delayed native errors cannot retry it twice.
    if (server != null &&
        !_instanceFallbackDisqualified &&
        !_networkTransportFailure &&
        !_sourceBackendRetryable &&
        _playbackSources.length < _maxPlaybackSources) {
      final frontend = _unsignedDashRecovery(source, server);
      if (frontend != null) {
        _playbackSourceIndex++;
        _playbackSources.insert(_playbackSourceIndex, frontend);
        await _setupPlaybackSource(recoverUnsigned: true);
        return;
      }
    }
    if (_playbackSourceIndex + 1 >= _playbackSources.length) {
      // One observation per route. A transient failure of one representation
      // says little about account reliability while another can still play.
      if (_nativeStartupTransportFailure == true &&
          !_instanceFallbackDisqualified) {
        _recordDecoderOutcome(generation, sourceIndex, success: false);
      }
      final refresh = _sourceBackendRetryable &&
          (_recoveringInitializedPlayback ||
              state.video?.downloadPlaybackOnly == true);
      final recovered = refresh
          ? await _recoverPlayback(generation, sourceIndex)
          : await _recoverBackend(generation, sourceIndex);
      if (!recovered && _isCurrentAttempt(generation, sourceIndex)) {
        _sourceMediaOriginBlocked |= _indexedMediaOriginBlocked;
        _emitTerminalPlaybackError();
      }
      return;
    }
    if (_playbackSources[sourceIndex + 1].playbackCache?['download'] is Map) {
      final admitted = await _qualityRouteIsCurrent();
      if (!_isCurrentAttempt(generation, sourceIndex)) return;
      if (!admitted) {
        _emitTerminalPlaybackError();
        return;
      }
      _reportQualityFailure();
    }
    _playbackSourceIndex++;
    await _setupPlaybackSource();
  }

  Future<bool> _recoverPlayback(int generation, int sourceIndex) async {
    final video = state.video;
    final controller = videoController;
    if (!_isCurrentAttempt(generation, sourceIndex)) return true;
    if (_backendRecoveryPending) return true;
    if (_playbackOffline ||
        !_sourceBackendRetryable ||
        video == null ||
        _pendingInstanceFallback != null) {
      return false;
    }
    bool active() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(state.video, video) &&
        identical(videoController, controller) &&
        !player.state.isAudio;
    final resumeAt = _resumePosition;
    _backendRecoveryPending = true;
    var tryAlternate = false;
    try {
      final replacement =
          await player.refreshCurrentPlayback(video, isCurrent: active);
      if (!active()) return true;
      if (replacement != null) {
        emit(state.copyWith(video: replacement));
        _backendRecoveryPending = false;
        await _playVideo(false,
            startAt: _pendingSeek ?? resumeAt,
            preservePlaybackIntent: true,
            previousMediaFailure: _lastMediaHttpFailure,
            recoveringPlayback: true);
        return true;
      }
      tryAlternate = true;
    } catch (error) {
      if (!active()) return true;
      if (error is PlaybackNetworkOffline) {
        _emitTerminalPlaybackError(
            reason: PlaybackFailureReason.networkOffline);
        return true;
      }
      // Access denials, cooldowns and privacy refusals never authorize another
      // route. Only classified transient failures may use the existing budget.
      tryAlternate = isPlaybackMetadataRetryable(error);
      if (!tryAlternate && _finishMediaRecoveryWithMetadataError(error)) {
        return true;
      }
    } finally {
      if (generation == _playbackGeneration) _backendRecoveryPending = false;
    }
    return tryAlternate && await _recoverBackend(generation, sourceIndex);
  }

  bool _finishMediaRecoveryWithMetadataError(Object error) {
    if (_lastMediaHttpFailure == null) return false;
    _emitTerminalPlaybackError(
        cause: error, stage: RecordingFailureStage.metadata);
    return true;
  }

  Future<bool> _recoverBackend(int generation, int sourceIndex) async {
    final video = state.video;
    final controller = videoController;
    if (!_isCurrentAttempt(generation, sourceIndex)) return true;
    if (_backendRecoveryPending) return true;
    if (_playbackOffline ||
        (!_sourceBackendRetryable && !_sourceInstanceRetryable) ||
        video == null) {
      return false;
    }
    bool active() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(state.video, video) &&
        identical(videoController, controller) &&
        !player.state.isAudio;
    final resumeAt = _resumePosition;
    _backendRecoveryPending = true;
    try {
      if (_sourceBackendRetryable && video.backendPlayback != null) {
        Video? replacement;
        try {
          replacement = await player.retryPlaybackBackend(
            video,
            isCurrent: active,
            onRetry: (request) {
              if (active() &&
                  player.setRequestedBackend(video.videoId, request)) {
                player.setEvent(MediaEvent(
                    state: MediaState.loading,
                    type: MediaEventType.backendRetry,
                    value: request.label));
              }
            },
          );
        } catch (error) {
          if (error is PlaybackNetworkOffline && active()) {
            _emitTerminalPlaybackError(
                reason: PlaybackFailureReason.networkOffline);
            return true;
          }
          if (!isPlaybackMetadataRetryable(error)) {
            return !active() || _finishMediaRecoveryWithMetadataError(error);
          }
        }
        if (!active()) return true;
        if (replacement != null) {
          player.reportBackendVideoLoaded(replacement);
          emit(state.copyWith(video: replacement));
          _backendRecoveryPending = false;
          await _playVideo(false,
              startAt: _pendingSeek ?? resumeAt,
              preservePlaybackIntent: true,
              previousMediaFailure: _lastMediaHttpFailure);
          return true;
        }
      }
      final route = video.playbackConnection ?? video.backendPlayback;
      final plan = route?.activityRoute;
      if (_sourceMediaOriginBlocked ||
          _instanceFallbackDisqualified ||
          _usingSavedRendition ||
          video.downloadPlaybackOnly ||
          route?.manualSelection == true ||
          (plan == null
              ? route?.isInstanceFallback == true ||
                  PlaybackInstanceFallback.preference(db) == null
              : !plan.hasBackups)) {
        return false;
      }
      final alternate =
          await player.tryPlaybackInstanceFallback(video, isCurrent: active);
      if (!active()) return true;
      if (alternate == null) return false;
      final previous = _pendingInstanceFallback?.previous ?? video;
      _backendRecoveryPending = false;
      try {
        await _playVideo(false,
            startAt: _pendingSeek ?? resumeAt,
            preservePlaybackIntent: true,
            instanceFallback: (previous: previous, alternate: alternate));
      } finally {
        if (identical(_pendingInstanceFallback?.alternate, alternate)) {
          _emitTerminalPlaybackError();
        }
      }
      return true;
    } catch (error) {
      if (error is PlaybackNetworkOffline && active()) {
        _emitTerminalPlaybackError(
            reason: PlaybackFailureReason.networkOffline);
        return true;
      }
      // API and decoder diagnostics can contain signed URLs. The existing
      // terminal state is enough here; do not log request data during recovery.
      return !active();
    } finally {
      if (generation == _playbackGeneration) _backendRecoveryPending = false;
    }
  }

  Future<void> _setupPlaybackSource(
      {bool seekAfterSetup = true,
      bool allowEarlyStart = false,
      bool adoptedPausedSource = false,
      bool recoverUnsigned = false}) async {
    unawaited(_nativePositionSubscription?.cancel());
    _nativePositionSubscription = null;
    if (!_isCurrentAttempt(_playbackGeneration, _playbackSourceIndex)) return;
    _cancelRewindHold?.call();
    _endSpeedBoost?.call();
    _initialSpeedApplication = null;
    player.beginDecoderPlaybackSource();
    _sourceBackendRetryable = false;
    _nativeStartupTransportFailure = null;
    _networkTransportFailure = false;
    _sourceMediaOriginBlocked = false;
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    final parentPositionGeneration = player.playbackPositionGeneration;
    final occurrence = player.state.currentQueueId;
    if (occurrence != null) {
      player.reportVideoDecoderDuration(
          occurrence, parentPositionGeneration, null);
    }
    var source = _playbackSources[sourceIndex];
    final cancelled = _setupCancellation.future;
    final previousSetup = _controllerSetup;
    if (previousSetup != null) {
      try {
        await Future.any([previousSetup, cancelled]);
      } catch (_) {}
      if (!_isCurrentAttempt(generation, sourceIndex)) return;
    }

    final server = _playbackServer;
    final videoId = _playbackVideoId;
    if (source.videoFormat == BetterPlayerVideoFormat.dash &&
        source.inlineDashManifest == null &&
        server != null &&
        videoId != null &&
        !allowsMediaCompanion(server, Uri.parse(source.url))) {
      String? resolved;
      String? downloadedManifest;
      final androidMedia =
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
      final hasNativeCompanionContext =
          androidMedia && source.mediaCompanions != null;
      final canUseInlineManifest = androidMedia && state.video?.liveNow != true;
      String? generateManifest({bool allowCompanionTracks = false}) {
        final video = _qualityMetadata ?? state.video;
        if (!canUseInlineManifest || video == null) return null;
        return buildWatchDashManifest(video, server, Uri.parse(source.url),
            allowCompanionTracks: allowCompanionTracks);
      }

      // The onion API already supplies signed adaptive media URLs. Its browser
      // manifest redirects to the public origin and requires a separate watch
      // session, so use complete API tracks directly through the selected onion.
      String? inlineManifest =
          isNerdVpnOnionUrl(server.url) ? generateManifest() : null;
      var generatedManifest = inlineManifest != null;
      var missingCheck = false;
      var blockedRedirect = false;
      if (!generatedManifest) {
        final lookup = HttpRequestCancellation();
        try {
          resolved = await Future.any([
            lookup.run(() => service.dashManifestResolver.resolve(
                source.url, videoId, server,
                hasNativeCompanionContext: hasNativeCompanionContext,
                recoverUnsigned: recoverUnsigned,
                onRecoverableHttpFailure: (failure) {
                  if (_isCurrentAttempt(generation, sourceIndex)) {
                    _lastMediaHttpFailure = failure;
                    _sourceInstanceRetryable = true;
                  }
                },
                isCurrent: _isCrossProfileFallback(_playbackOwner?.route)
                    ? () => _isCurrentAttempt(generation, sourceIndex)
                    : null,
                throwRetryable: state.video?.backendPlayback != null ||
                    _recoveringInitializedPlayback ||
                    _playbackOwner?.route.activityRoute?.hasBackups == true ||
                    PlaybackInstanceFallback.preference(db) != null,
                onMissingCheck: () => missingCheck = true,
                onMediaOriginBlocked:
                    androidMedia ? () => blockedRedirect = true : null,
                onManifest: canUseInlineManifest
                    ? (content) => downloadedManifest = content
                    : null)),
            cancelled.then<String?>((_) => null),
          ]);
        } on BackendPlaybackFailure {
          if (!_isCurrentAttempt(generation, sourceIndex)) return;
          _sourceBackendRetryable = true;
        } catch (error) {
          if (error is! NerdVpnAccessRequired &&
              error is! InvidiousServiceError &&
              error is! GatewayAuthenticationRequired &&
              error is! GatewayTransportUnavailable &&
              error is! HandshakeException &&
              !(error is SocketException && error.osError == null)) {
            rethrow;
          }
          if (_isCurrentAttempt(generation, sourceIndex)) {
            if (_savedQualitySource != null && !_downloadReuseFailed) {
              // A manifest refusal does not authorize another remote request.
              // The already verified local rendition still needs current
              // session admission, and remains subject to native read guards.
              await _restoreSavedQualitySource(generation, sourceIndex,
                  refuseNetwork: true);
            } else {
              _emitTerminalPlaybackError(cause: error);
            }
          }
          return;
        } finally {
          lookup.cancel();
        }
        inlineManifest = resolved == null ? null : downloadedManifest;
      }
      if (!_isCurrentAttempt(generation, sourceIndex)) return;
      final hasGeneratedFallback = _playbackSources.any((candidate) =>
          candidate.url == source.url && candidate.inlineDashManifest != null);
      if (resolved == null &&
          inlineManifest == null &&
          (missingCheck || blockedRedirect) &&
          !_sourceBackendRetryable &&
          !hasGeneratedFallback) {
        inlineManifest = generateManifest(
            allowCompanionTracks: blockedRedirect && hasNativeCompanionContext);
        // A missing check can leave only approved Companion tracks even
        // when there was no cross-origin redirect to classify.
        if (missingCheck && !blockedRedirect && hasNativeCompanionContext) {
          inlineManifest ??= generateManifest(allowCompanionTracks: true);
        }
        generatedManifest = inlineManifest != null;
      }
      if (resolved == null && inlineManifest == null) {
        _sourceMediaOriginBlocked = blockedRedirect;
        _sourceFailurePending = true;
        await _handleSourceFailure(generation, sourceIndex);
        return;
      }
      source = source.copyWith(
        url: resolved,
        headers: resolved != null &&
                allowsMediaCompanion(server, Uri.parse(resolved))
            ? const {}
            : source.headers,
        playbackCache: _isCrossProfileFallback(_playbackOwner?.route) ||
                (_qualityMetadata ?? state.video) == null
            ? null
            : playbackCacheIdentity(
                video: (_qualityMetadata ?? state.video)!,
                server: server,
                sourceUrl: resolved ?? source.url,
                mediaCompanions: source.mediaCompanions != null,
                companionPolicy:
                    _watchCompanionCachePolicy(_playbackOwner?.route),
                sessionId: source.playbackCache?['sessionId'] as String? ??
                    '$generation',
              ),
        inlineDashManifest: inlineManifest,
        // Generated audio groups lack language labels. Media3 selects audio.
        useAsmsAudioTracks: generatedManifest ? false : null,
      );
      _playbackSources[sourceIndex] = source;
    }

    _listenForPlaybackEvents(generation, parentPositionGeneration);
    // Any subsequent error belongs to the source that reached the decoder.
    _lastMediaHttpFailure = null;
    final selectedTrack = _selectedResolution(source);
    if (selectedTrack != null) {
      emit(state.copyWith(selectedNonDashTrack: selectedTrack));
    }
    final format = source.inlineDashManifest == null
        ? source.videoFormat.toString()
        : source.useAsmsAudioTracks == false
            ? 'DASH from metadata byte indexes'
            : 'DASH supplied in memory';
    log.info('Playing $format source from ${Uri.parse(source.url).host}');
    final startPosition = _pendingSeek ?? _playbackStartAt;
    final startSeekRevision = _seekRevision;
    final androidNetworkVod = !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        !_playbackOffline &&
        source.type == BetterPlayerDataSourceType.network &&
        state.video?.liveNow != true;
    var length = state.video?.lengthSeconds ?? 0;
    if (length <= 0 &&
        androidNetworkVod &&
        startPosition > Duration.zero &&
        videoId != null &&
        !player.state.hasEditedDownloadTimeline) {
      length = db.getVideoPlaybackProgress(videoId).durationSeconds ?? 0;
    }
    final nativeStart = androidNetworkVod &&
            source.videoFormat != BetterPlayerVideoFormat.hls &&
            startPosition >= Duration.zero &&
            startPosition.inSeconds < length
        ? startPosition
        : null;
    final initialDashHeight =
        androidNetworkVod && source.videoFormat == BetterPlayerVideoFormat.dash
            ? _videoQuality ?? 0
            : null;
    var setupFailed = false;
    var setup = Future<void>.value();
    final nextSource = _playbackSources.elementAtOrNull(
        sourceIndex + (_hasPublishedDashFallback(sourceIndex) ? 2 : 1));
    final nextHeight = nextSource == null
        ? null
        : videoQualityHeight(_selectedResolution(nextSource) ?? '');
    final fastDashStartupFallback =
        source.videoFormat == BetterPlayerVideoFormat.dash &&
            nextSource?.videoFormat == BetterPlayerVideoFormat.other &&
            nextHeight != null &&
            nextHeight > 0 &&
            (_videoQuality == null || nextHeight == _videoQuality);
    final local = _localSubtitleSource;
    final localPlayback = _localSubtitlePlayback;
    if (local != null &&
        localPlayback != null &&
        _isLocalSubtitlePlaybackCurrent(localPlayback)) {
      final track = _newLocalSubtitleSource(
        localPlayback,
        local.name!,
        selectedByDefault: _localSubtitleSelected,
      );
      _localSubtitleSource = track;
      source = source.copyWith(
        subtitles: [track, ...?source.subtitles],
        notificationConfiguration: source.notificationConfiguration,
        bufferingConfiguration: source.bufferingConfiguration,
      );
    }
    _mountedLocalSubtitlePlayback = localPlayback;
    final controller = videoController;
    final watchVideo = state.video;
    final preferenceOwner = _pendingInstanceFallback?.previous ?? watchVideo;
    final watchPreference = preferenceOwner == null
        ? null
        : player.watchAudioPreferenceFor(preferenceOwner);
    final previousManifest = preferenceOwner == null
        ? null
        : player.watchManifestFor(preferenceOwner);
    final restoreAudioTrack = source.useAsmsAudioTracks != false;
    BetterPlayerAsmsAudioTrack? selectInitialAudioTrack(
        List<BetterPlayerAsmsAudioTrack> tracks) {
      if (!_isCurrentAttempt(generation, sourceIndex) ||
          watchVideo == null ||
          tracks.isEmpty) {
        return null;
      }
      if (_audioSourceTrialActive) {
        return _matchingAudioTrack(_audioSourceTrialTarget, tracks);
      }
      final explicitChoice = player.savedWatchAudioTrackId != null ||
          player.hasLocalWatchAudioChoice;
      return (explicitChoice
              ? _preferredManifestAudioTrack(_qualityMetadata ?? watchVideo,
                  tracks, watchPreference?.trackId, previousManifest)
              : null) ??
          _knownDefaultAudioTrack(tracks, _qualityMetadata ?? watchVideo);
    }

    AppLifecycleListener? startupLifecycle;
    StreamSubscription<Object?>? startupOwner;
    final earlyStartEligible = nativeStart != null &&
        player.desktopVolume.value == 1 &&
        sourceIndex == 0 &&
        allowEarlyStart &&
        !_recoveringInitializedPlayback &&
        _pendingInstanceFallback == null &&
        state.video?.isUpcoming != true &&
        source.drmConfiguration == null &&
        source.playbackCache?['download'] == null &&
        source.playbackCache?['cachedMusic'] == null &&
        (source.videoFormat == BetterPlayerVideoFormat.other ||
            (source.inlineDashManifest != null &&
                source.useAsmsAudioTracks == false));

    bool canStartPlayback() {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if ((lifecycle != null && lifecycle != AppLifecycleState.resumed) ||
          !_isCurrentAttempt(generation, sourceIndex) ||
          !_shouldPlay ||
          _terminalErrorSent ||
          _backendRecoveryPending ||
          startSeekRevision != _seekRevision ||
          _pendingPlaybackSpeed != null ||
          _playbackSpeed != 1 ||
          _playbackPitchSemitones != 0) {
        return false;
      }
      startupLifecycle = AppLifecycleListener(onStateChange: (state) {
        if (state != AppLifecycleState.resumed &&
            identical(videoController, controller)) {
          controller?.videoPlayerController?.cancelPendingStartupPlay();
        }
      });
      startupOwner = player.stream.listen((_) {
        if (identical(videoController, controller) &&
            (!_isCurrentAttempt(generation, sourceIndex) || !_shouldPlay)) {
          controller?.videoPlayerController?.cancelPendingStartupPlay();
        }
      });
      return true;
    }

    try {
      setup = adoptedPausedSource
          ? Future<void>.value()
          : controller?.setupDataSource(source,
                  initialPosition: nativeStart,
                  initialDashHeight: initialDashHeight,
                  fastDashStartupFallback: fastDashStartupFallback,
                  initialAudioTrackSelector:
                      restoreAudioTrack ? selectInitialAudioTrack : null,
                  canStartPlayback:
                      earlyStartEligible ? canStartPlayback : null) ??
              Future<void>.value();
      // The source has cleared the previous video's cues synchronously.
      _restoreSubtitleTiming(generation);
      _controllerSetup = setup;
      _controllerSetupAttempt =
          (generation: generation, sourceIndex: sourceIndex);
      if (adoptedPausedSource) {
        // Promotion may have lifted the network limits before this listener
        // was attached. Replay the actual outcome through ordinary startup
        // recovery, including refusals.
        final outcome = controller?.currentSourceInitializationEvent;
        if (outcome != null) _videoListener?.call(outcome);
      }
      await Future.any([setup, cancelled]);
    } catch (error) {
      setupFailed = true;
      if (_isCurrentAttempt(generation, sourceIndex)) {
        final details = error is PlatformException ? error.details : null;
        final native = videoController?.videoPlayerController?.value;
        _networkTransportFailure |=
            (details is Map && details['networkTransportFailure'] == true) ||
                native?.networkTransportFailure == true;
        if (((details is Map && details['nadekoMediaRefused'] == true) ||
                native?.nadekoMediaRefused == true) &&
            _reportNadekoMediaRefusal()) {
          return;
        }
        if ((details is Map && details['nerdVpnRateLimited'] == true) ||
            native?.nerdVpnRateLimited == true) {
          _reportNativeRefusal(429);
          return;
        }
        _lastMediaHttpFailure = _nativeHttpFailure(
            (details is Map ? details['httpStatus'] : null) ??
                native?.httpStatus);
        final blocked =
            (details is Map && details['mediaOriginBlocked'] == true) ||
                native?.mediaOriginBlocked == true;
        _sourceMediaOriginBlocked |= blocked;
        if (!blocked &&
            _reportNativeRefusal(
                (details is Map ? details['refusalStatus'] : null) ??
                    native?.refusalStatus)) {
          return;
        }
        final retryable =
            (details is Map && details['backendRetryable'] == true) ||
                native?.backendRetryable == true;
        _sourceBackendRetryable |= retryable;
        _sourceInstanceRetryable |= retryable ||
            (details is Map && details['instanceRetryable'] == true) ||
            native?.instanceRetryable == true;
        _instanceFallbackDisqualified |=
            (details is Map && details['instanceRetryDisallowed'] == true) ||
                native?.instanceRetryDisallowed == true;
        if (!_playbackInitialized) {
          _nativeStartupTransportFailure = retryable;
        }
      }
    } finally {
      startupLifecycle?.dispose();
      unawaited(startupOwner?.cancel());
      if (identical(videoController, controller) &&
          (setupFailed ||
              !_isCurrentAttempt(generation, sourceIndex) ||
              !_shouldPlay)) {
        controller?.videoPlayerController?.cancelPendingStartupPlay();
      }
      if (identical(_controllerSetup, setup)) {
        _controllerSetup = null;
        _controllerSetupAttempt = null;
      }
    }

    if (!_isCurrentAttempt(generation, sourceIndex) ||
        _backendRecoveryPending ||
        _terminalErrorSent) {
      return;
    }
    if (_audioSourceTrialActive &&
        (setupFailed || _audioSourceTrialFailed || _sourceFailurePending)) {
      _audioSourceTrialFailed = true;
      return;
    }
    if (setupFailed || _sourceFailurePending) {
      _sourceFailurePending = true;
      await _handleSourceFailure(generation, sourceIndex);
    } else {
      final fallback = _pendingInstanceFallback;
      if (fallback != null) {
        if (!player.commitPlaybackInstanceFallback(
            fallback.previous, fallback.alternate)) {
          _emitTerminalPlaybackError();
          return;
        }
        _pendingInstanceFallback = null;
      }
      final video = state.video;
      if (!_audioSourceTrialActive &&
          !_playbackOffline &&
          parentPositionGeneration == player.playbackPositionGeneration &&
          video != null &&
          server != null &&
          source.playbackCache?['download'] is! Map) {
        if (source.videoFormat == BetterPlayerVideoFormat.other) {
          player.rememberWatchProgressiveAudio(
              video,
              source.url,
              watchAudioTrackIdForProgressiveUrl(
                  _qualityMetadata ?? video, server, source.url));
        } else {
          _rememberManifestAudio(video, source);
        }
      }
      final native = videoController?.videoPlayerController;
      if (native?.value.initialized == true &&
          native?.value.hasError == false) {
        _recordDecoderOutcome(generation, sourceIndex, success: true);
      }
      var openingPosition = native?.value.position;
      final openingSeekRevision = _seekRevision;
      _nativePositionSubscription =
          native?.nativePositionStream.listen((position) {
        if (!_isCurrentAttempt(generation, sourceIndex) ||
            !_playbackInitialized ||
            _waitingForInitialSeek ||
            _terminalErrorSent ||
            _backendRecoveryPending) {
          return;
        }
        if (_cancelRewindHold != null) {
          if (_nativeRewindActive && position != player.state.position) {
            player.reportVideoRewindPosition(position);
          }
          return;
        }
        if (_pendingSeek != null) return;
        final value = native.value;
        final clockState = value.isBuffering
            ? MediaState.buffering
            : value.isPlaying && !value.hasError
                ? MediaState.playing
                : MediaState.pause;
        player.setEvent(MediaEvent<Duration>(
          type: MediaEventType.playbackSample,
          value: position,
          state: clockState,
        ));
        // The controller and UI each throttle steady progress. The first
        // advancing sample from this source should reach the UI immediately.
        if (openingPosition case final start?
            when _isCurrentAttempt(generation, sourceIndex) &&
                openingSeekRevision == _seekRevision &&
                clockState == MediaState.playing &&
                position > start) {
          openingPosition = null;
          player.setEvent(MediaEvent<Duration>(
              type: MediaEventType.progress,
              state: MediaState.playing,
              value: position));
        }
      });
      if (initialDashHeight == null &&
          !_playbackOffline &&
          (source.videoFormat == BetterPlayerVideoFormat.dash ||
              source.videoFormat == BetterPlayerVideoFormat.hls) &&
          (_videoQuality ?? 0) > 0) {
        // Manifest track discovery runs independently of native setup. Apply a
        // resolution cap here so slow discovery cannot lose the saved choice.
        // Do not carry a previous video's width or bitrate into the new video.
        videoController?.setTrack(BetterPlayerAsmsTrack(
            null, 2147483647, _videoQuality, 2147483647, null, null, null));
      }
      if (nativeStart != null && startSeekRevision == _seekRevision) {
        _pendingSeek = null;
        _waitingForInitialSeek = false;
        // The decoder starts at the resume position without a seek event.
        // Publish it even if playback was paused before initialization.
        player.setEvent(MediaEvent(
            state: MediaState.ready,
            type: MediaEventType.progress,
            value: position()));
      }
      // A controller-wide startAt would seek every HLS replacement back to
      // the first source's start. Resume only this load, unless the user
      // already sought while its playback speed was being restored.
      final resumeRevision = _seekRevision;
      await _initialSpeedApplication;
      if (!_isCurrentAttempt(generation, sourceIndex) ||
          _backendRecoveryPending ||
          _terminalErrorSent) {
        return;
      }
      final pendingSeek = _pendingSeek;
      if (resumeRevision == _seekRevision &&
          ((nativeStart == null && seekAfterSetup) || pendingSeek != null)) {
        await seek(pendingSeek ?? _playbackStartAt, restorePlayIntent: false);
      }
      if (!_isCurrentAttempt(generation, sourceIndex) ||
          _backendRecoveryPending ||
          _terminalErrorSent) {
        return;
      }
      try {
        if (player.desktopVolume.value != 1) {
          await _applyDesktopVolume();
          if (!_isCurrentAttempt(generation, sourceIndex) ||
              _backendRecoveryPending ||
              _terminalErrorSent) {
            return;
          }
        }
        if (_shouldPlay) {
          await videoController?.play();
        } else {
          await videoController?.pause();
        }
        if (_isCurrentAttempt(generation, sourceIndex) &&
            !_terminalErrorSent &&
            state.video != null) {
          player.reportBackendPlaybackReady(
              state.video!.videoId, state.video!.backendPlayback,
              playing: _shouldPlay);
          player.reportPlaybackRecoveryReady(state.video!,
              playing: _shouldPlay);
          _sourceContinuationIsCurrent = null;
        }
      } catch (_) {
        if (_isCurrentAttempt(generation, sourceIndex)) {
          _emitTerminalPlaybackError();
        }
      }
    }
  }

  @override
  Future<void> toggleDash({VoidCallback? onQualityFailure}) async {
    log.fine('toggle dash');
    if (_usingSavedRendition || _qualityMetadata != null) {
      if (!await prepareVideoTracks()) return;
      final useDash = !isUsingDash();
      final progressive = _onlineQualitySources.values
          .where(
              (source) => source.videoFormat == BetterPlayerVideoFormat.other)
          .toList();
      final preferred = preferredVideoQualityIndex(
          progressive
              .map((source) =>
                  videoQualityHeight(_selectedResolution(source) ?? ''))
              .toList(),
          _videoQuality);
      final source = useDash
          ? _qualityDashSources.firstOrNull
          : progressive.elementAtOrNull(preferred ?? 0);
      if (source == null || !await _qualityRouteIsCurrent()) return;
      final generation = _playbackGeneration;
      await settings.toggleDash(useDash);
      if (generation != _playbackGeneration ||
          !await _qualityRouteIsCurrent()) {
        return;
      }
      _selectPreparedQualitySource(source, onQualityFailure: onQualityFailure);
      return;
    }
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    final useDash = !isUsingDash();
    await player.saveProgress(_resumePosition.inSeconds);
    if (!_isCurrentAttempt(generation, sourceIndex)) return;
    await settings.toggleDash(useDash);
    if (!_isCurrentAttempt(generation, sourceIndex)) return;
    await playVideo(false,
        startAt: _resumePosition, preservePlaybackIntent: true);
  }

  @override
  switchVideo(Video video, {Duration? startAt}) {
    emit(state.copyWith(startAt: startAt, video: video, offlineVideo: null));
    playVideo(false, startAt: startAt);
  }

  @override
  togglePlaying() {
    if (videoController != null) {
      (_backendRecoveryPending ? _requestedPlaying : isPlaying())
          ? pause()
          : play();
      emit(state.copyWith());
    }
  }

  @override
  toggleControls(bool visible) {
    videoController?.setControlsEnabled(visible);
  }

  @override
  Future<void> playVideo(bool offline,
          {Duration? startAt,
          bool preservePlaybackIntent = false,
          bool recoveringPlayback = false}) =>
      _playVideo(offline,
          startAt: startAt,
          preservePlaybackIntent: preservePlaybackIntent,
          recoveringPlayback: recoveringPlayback);

  Future<void> _playVideo(bool offline,
      {Duration? startAt,
      bool preservePlaybackIntent = false,
      bool recoveringPlayback = false,
      InvidiousServiceError? previousMediaFailure,
      ({Video previous, Video alternate})? instanceFallback}) async {
    if (player.state.isAudio) {
      return;
    }
    final currentVideo = state.video;
    if (!offline &&
        currentVideo != null &&
        player.state.currentQueueId == playbackQueueId(currentVideo)) {
      player.decoderPlaybackNetworkHandoff
          .begin(player.decoderNetworkPlaybackOccurrence);
    }
    _clearDiscoveredAudio();
    _cancelRewindHold?.call();
    _endSpeedBoost?.call();
    dismissSubtitleFailure();
    _backendRecoveryPending = false;
    _recoveringInitializedPlayback = recoveringPlayback;
    _pendingSeek = null;
    _playbackOffline = offline;
    // Only an automatic refresh of this recording on the same instance carries
    // a prior HTTP failure. A new selection, explicit Retry or backup starts fresh.
    _lastMediaHttpFailure = previousMediaFailure;
    if (!preservePlaybackIntent) {
      _instanceFallbackDisqualified = false;
      _downloadReuseFailed = false;
      _requestedPlaying = player.shouldStartPlayback;
    }
    final generation = _nextPlaybackGeneration();
    if (generation > 1 && _pendingPlaybackSpeed != null) {
      // A selection on the previous load cannot become the next video's rate.
      _pendingPlaybackSpeed = null;
      _speedSelectionRevision++;
      super.setSpeed(_playbackSpeed);
    }
    _subtitleTimingPlayback = null;
    _clearQualityPreparation();
    bindPlaybackGeneration();
    if (_controllerSetup != null) {
      _controllerSetup = null;
      _controllerSetupAttempt = null;
      disposeControllers();
    }
    _playbackSourceIndex = 0;
    _playbackInitialized = false;
    _decoderOutcomeRecorded = false;
    _terminalErrorSent = false;
    _sourceBackendRetryable = false;
    _sourceInstanceRetryable = false;
    _sourceMediaOriginBlocked = false;
    _indexedMediaOriginBlocked = false;
    _sourceFailurePending = false;
    _failedSubtitle = null;
    var newState = state.copyWith(
        video: instanceFallback?.alternate ?? state.video,
        startAt: startAt,
        subtitleFailed: false);
    _playbackOwner = null;
    _sourceContinuationIsCurrent = null;
    _instanceConnectionIsCurrent = null;
    _pendingInstanceFallback = instanceFallback;
    _playbackVideoId = null;
    if (newState.video != null || newState.offlineVideo != null) {
      final idedVideo = offline ? newState.offlineVideo! : newState.video!;
      final tuning = player.playbackTuningFor(idedVideo);
      _playbackPitchSemitones = tuning.pitch;
      if (_pendingPlaybackSpeed == null) _playbackSpeed = tuning.speed;
      final isWatch = offline
          ? newState.offlineVideo!.musicMetadata == null
          : newState.video!.musicMetadata == null;
      final localPlayback = WatchLocalSubtitles.supported &&
              isWatch &&
              !player.state.hasEditedDownloadTimeline
          ? (
              owner: (profileId: db.profileId, videoId: idedVideo.videoId),
              occurrence: player.playbackPositionGeneration,
            )
          : null;
      if (_localSubtitlePlayback != localPlayback) {
        _localSubtitlePlayback = localPlayback;
        _mountedLocalSubtitlePlayback = null;
        _localSubtitleSource = null;
        _localSubtitleSelected = false;
      }
      if (localPlayback != null && _localSubtitleSource == null) {
        final name = await _readLocalSubtitleName(localPlayback.owner);
        if (!_isCurrentAttempt(generation, 0)) return;
        if (name != null && _isLocalSubtitlePlaybackCurrent(localPlayback)) {
          _localSubtitleSource = _newLocalSubtitleSource(localPlayback, name);
        }
      }
      if (_qualityVideoId != idedVideo.videoId) {
        _qualityVideoId = idedVideo.videoId;
        _videoQuality = settings.state.rememberVideoQuality
            ? settings.state.lastVideoQuality
            : null;
      }
      newState = newState.copyWith(bufferPosition: Duration.zero);

      if (startAt == null &&
          !player.state.hasEditedDownloadTimeline &&
          newState.video?.liveNow != true &&
          newState.video?.isUpcoming != true) {
        startAt = db.getVideoPlaybackProgress(idedVideo.videoId).automaticStart(
            newState.video?.lengthSeconds ??
                newState.offlineVideo?.lengthSeconds);
      }

      WatchPausedDecoder? preparedWatch;
      _playbackStartAt = startAt ?? Duration.zero;
      _waitingForInitialSeek = _playbackStartAt > Duration.zero;
      if (offline) {
        final downloaded = newState.offlineVideo!;
        final path = await downloaded.effectivePath;
        final videoPath = !kIsWeb &&
                defaultTargetPlatform == TargetPlatform.linux &&
                path.startsWith('file:')
            ? Uri.parse(path).toFilePath(windows: false)
            : path;
        if (!_isCurrentAttempt(generation, 0)) return;

        _playbackSources = [
          BetterPlayerDataSource(
            Uri.tryParse(videoPath)?.scheme == 'content'
                ? BetterPlayerDataSourceType.network
                : BetterPlayerDataSourceType.file,
            videoPath,
            videoFormat: BetterPlayerVideoFormat.other,
            liveStream: false,
            subtitles: [
              if (downloaded.captionLabel != null)
                BetterPlayerSubtitlesSource(
                  type: BetterPlayerSubtitlesSourceType.memory,
                  name: downloaded.captionLabel,
                  contentLoader: () async =>
                      File(await downloaded.subtitlePath).readAsString(),
                  selectedByDefault: settings.state.rememberSubtitles &&
                      settings.state.lastSubtitles == downloaded.captionLabel,
                ),
            ],
            useAsmsSubtitles: false,
          )
        ];
      } else {
        final database = db;
        final playback = newState.video?.backendPlayback;
        final connection = playback ?? newState.video?.playbackConnection;
        final selectedServer = connection?.activityRoute != null
            ? connection!.preferredServer
            : await database.getCurrentlySelectedServer();
        if (!_isCurrentAttempt(generation, 0) || player.state.isAudio) {
          return;
        }
        if (connection != null &&
            !connection.matchesPlaybackConnection(database, selectedServer)) {
          // Cached queue entries may outlive credentials or proxy changes.
          // The parent refetches these; direct decoder admission fails closed.
          _playbackSources = const [];
          _emitTerminalPlaybackError();
          return;
        }
        final server = connection?.server ?? selectedServer;
        if (instanceFallback == null) {
          player.setRequestedBackend(newState.video!.videoId, playback);
        }
        _playbackOwner = (
          route: connection ?? BackendPlayback(selectedServer),
          queueId: player.state.currentQueueId,
          database: database,
        );
        final admittedOwner = _playbackOwner;
        if (connection != null && connection.isInstanceFallback) {
          final queueId = player.state.currentQueueId;
          _instanceConnectionIsCurrent = () {
            if (!identical(db, database) ||
                player.state.isAudio ||
                player.state.currentQueueId != queueId) {
              return false;
            }
            return connection.isAdmitted(database);
          };
        }
        _playbackVideoId = newState.video!.videoId;
        var blockedMediaOrigin = false;
        // The saved setting orders the adaptive and progressive sources.
        // Within the progressive candidates, keep the known audio track.
        final preferredAudioTrack = player
            .watchAudioPreferenceFor(
                instanceFallback?.previous ?? newState.video!)
            ?.trackId;
        preparedWatch =
            WatchPreparedSelection._decoderForVideo(newState.video!);
        final sources = _buildPlaybackDataSources(
          newState.video!,
          server,
          preferDash: settings.state.useDash,
          preferProgressiveStartup: _canStartNerdVpnProgressive,
          playbackCacheSession: preparedWatch?._cacheSession,
          preferredQuality: _videoQuality,
          preferredAudioTrack: preferredAudioTrack,
          onBlockedMediaOrigin: () => blockedMediaOrigin = true,
          onBlockedIndexedMediaOrigin: () => _indexedMediaOriginBlocked = true,
          crossProfileIsCurrent: _isCrossProfileFallback(connection)
              ? () =>
                  !isClosed &&
                  !_terminalErrorSent &&
                  parentPlaybackGeneration ==
                      player.backendPlaybackGeneration &&
                  _playbackOwner == admittedOwner &&
                  _instanceConnectionIsCurrent?.call() == true
              : null,
          lastSubtitle: settings.state.rememberSubtitles
              ? settings.state.lastSubtitles
              : null,
        );
        final local = _downloadReuseFailed ||
                connection?.requiresFreshMedia == true ||
                connection?.isInstanceFallback == true ||
                connection?.activityRoute?.isPlaybackChoice == true
            ? null
            : await resolveDownloadPlaybackSource(
                database: db,
                video: newState.video!,
                server: server,
                audioOnly: false,
                requireSelectedAccount: connection?.activityRoute == null,
                sessionId:
                    '$generation:${DateTime.now().microsecondsSinceEpoch}',
                preferredQuality: _videoQuality,
                isCurrent: () =>
                    _isCurrentAttempt(generation, 0) && !player.state.isAudio);
        if (!_isCurrentAttempt(generation, 0) || player.state.isAudio) return;
        if (local != null) {
          final localPriority = preferredAudioTrack == null ||
                  local.download.audioTrackId == preferredAudioTrack
              ? 0
              : sources.lastIndexWhere((source) =>
                      source.videoFormat == BetterPlayerVideoFormat.other &&
                      watchAudioTrackIdForProgressiveUrl(
                              newState.video!, server, source.url) ==
                          preferredAudioTrack) +
                  1;
          final resolutions = <String, String>{
            // Preserve the first source's language-aware choice for each
            // quality when the mounted fallback is a saved file.
            for (final source
                in preferredAudioTrack == null ? sources : sources.reversed)
              ...?source.resolutions,
            if (local.videoQuality != null && localPriority == 0)
              local.videoQuality!: local.uri,
          };
          sources.insert(
              localPriority,
              BetterPlayerDataSource(
                // The platform source DTO accepts content/file URIs here and
                // carries the same initial-seek and guarded admission metadata.
                BetterPlayerDataSourceType.network,
                local.uri,
                videoFormat: BetterPlayerVideoFormat.other,
                liveStream: false,
                playbackCache: local.playbackCache,
                resolutions: resolutions.isEmpty ? null : resolutions,
                subtitles: sources.firstOrNull?.subtitles ??
                    [
                      if (local.download.captionLabel != null)
                        BetterPlayerSubtitlesSource(
                          type: BetterPlayerSubtitlesSourceType.memory,
                          name: local.download.captionLabel,
                          contentLoader: () async =>
                              File(await local.download.subtitlePath)
                                  .readAsString(),
                          selectedByDefault: settings.state.rememberSubtitles &&
                              settings.state.lastSubtitles ==
                                  local.download.captionLabel,
                        ),
                    ],
                useAsmsSubtitles: false,
              ));
        }
        if (sources.isEmpty) {
          _playbackSources = const [];
          _sourceMediaOriginBlocked = blockedMediaOrigin;
          if (newState.video?.downloadPlaybackOnly == true) {
            _downloadReuseFailed = true;
            emit(newState);
            _sourceBackendRetryable = true;
            if (await _recoverPlayback(generation, 0)) return;
          } else if (!blockedMediaOrigin &&
              isKnownPublicRecording(newState.video!) &&
              (connection?.activityRoute?.hasBackups ??
                  (PlaybackInstanceFallback.preference(db) != null))) {
            // A successful metadata response can still have no media to open.
            // Try the admitted backup before showing an unusable-source error.
            emit(newState);
            _sourceInstanceRetryable = true;
            if (await _recoverBackend(generation, 0)) return;
          }
          _sourceMediaOriginBlocked |= _indexedMediaOriginBlocked;
          _emitTerminalPlaybackError();
          return;
        }
        _playbackSources = sources;
        final selectedTrack = _selectedResolution(sources.first);
        if (selectedTrack != null) {
          newState = newState.copyWith(selectedNonDashTrack: selectedTrack);
        }
      }
      unawaited(setPlaybackScreenAwake(true));

      final reusedController = videoController != null;
      final first = _playbackSources.first;
      var adoptedPausedSource = false;
      if (preparedWatch != null) {
        final preview = preparedWatch;
        bool canAdopt() =>
            !reusedController &&
            isWatch &&
            _isCurrentAttempt(generation, 0) &&
            _playbackStartAt == Duration.zero &&
            _pendingSeek == null &&
            _playbackSpeed == 1 &&
            _playbackPitchSemitones == 0 &&
            _pendingPlaybackSpeed == null &&
            _localSubtitleSource == null &&
            _playbackOwner?.route.server == preview.route.server;
        if (canAdopt()) {
          final adopted = await preview._adopt(first,
              quality: _videoQuality,
              canAdopt: canAdopt,
              overlay: _watchOverlay());
          if (!_isCurrentAttempt(generation, 0)) {
            adopted?.dispose(forceDispose: true);
            return;
          }
          videoController = adopted;
          adoptedPausedSource = adopted != null;
        } else {
          watchPausedStage('adopt', 'activeIntentDeclined');
          unawaited(preview.close());
        }
      }
      if (!_isCurrentAttempt(generation, 0)) return;
      videoController ??= BetterPlayerController(
          _watchControllerConfiguration(settings, _watchOverlay()));
      if (!reusedController) {
        videoController!.setBetterPlayerGlobalKey(newState.key);
      }
      if (!_isCurrentAttempt(generation, 0)) return;
      emit(newState);
      final release = !reusedController &&
              !adoptedPausedSource &&
              !offline &&
              isWatch &&
              _playbackOwner?.queueId != null &&
              newState.video?.isUpcoming != true &&
              first.videoFormat == BetterPlayerVideoFormat.dash &&
              first.inlineDashManifest == null
          ? videoController?.prepareAndroidPlayer(first)
          : null;
      try {
        await _setupPlaybackSource(
            seekAfterSetup: reusedController || startAt != null,
            allowEarlyStart: !reusedController,
            adoptedPausedSource: adoptedPausedSource);
      } finally {
        release?.call();
      }
    }

    if (_isCurrentAttempt(generation, _playbackSourceIndex) &&
        !_backendRecoveryPending &&
        !_terminalErrorSent) {
      super.playVideo(offline);
    }
  }

  @override
  void switchToOfflineVideo(DownloadedVideo v) {
    emit(state.copyWith(video: null, offlineVideo: v));
    playVideo(true, startAt: player.state.startAt);
  }

  @override
  bool isPlaying() {
    return videoController?.isPlaying() ?? false;
  }

  @override
  void handleCommand(MediaCommand command) {
    if (_terminalErrorSent && command.type == MediaCommandType.pause) {
      // A queued parent Pause may arrive after its Retry failure was shown.
      // Stop the decoder without replacing that actionable error with Ready.
      pause();
      return;
    }
    if (command.type == MediaCommandType.play &&
        (_terminalErrorSent ||
            !_playbackInitialized ||
            _backendRecoveryPending)) {
      // Replay belongs to the decoder that skipped the segment.
      if (command.canExecute != null) return;
      // The base handler publishes Play immediately. A failed or loading
      // source must first complete admission before claiming playback.
      play();
      return;
    }
    super.handleCommand(command);
  }

  @override
  void pause() {
    _cancelRewindHold?.call();
    _endSpeedBoost?.call();
    _requestedPlaying = false;
    final controller = videoController;
    if (controller != null && controller.videoPlayerController != null) {
      controller.pause();
    }
  }

  @override
  void play() {
    _cancelRewindHold?.call();
    if (_terminalErrorSent) {
      unawaited(retryAfterFailure(
          audio: false, decoderGeneration: () => _playbackGeneration));
      return;
    }
    _requestedPlaying = true;
    if (_playbackInitialized && !_backendRecoveryPending && _shouldPlay) {
      videoController?.play();
    }
  }

  // Source setup applies play/pause itself immediately after this seek.
  @override
  Future<void> seek(Duration position, {bool restorePlayIntent = true}) async {
    _cancelRewindHold?.call();
    final controller = videoController;
    final nativeDuration = controller?.videoPlayerController?.value.duration;
    final generation = _playbackGeneration;
    final revision = ++_seekRevision;
    _pendingSeek = position;
    if (_controllerSetupAttempt != null) {
      controller?.videoPlayerController?.cancelPendingStartupPlay();
    }
    if (_backendRecoveryPending ||
        !_playbackInitialized ||
        _controllerSetupAttempt != null ||
        nativeDuration == null) {
      // TV remote input can arrive before native source initialization. Apply
      // only the latest position once that source is ready.
      return;
    }
    if (nativeDuration <= Duration.zero) {
      _pendingSeek = null;
      return;
    }
    await controller?.seekTo(position);
    if (isClosed ||
        generation != _playbackGeneration ||
        revision != _seekRevision ||
        !identical(videoController, controller) ||
        _terminalErrorSent ||
        _backendRecoveryPending) {
      return;
    }
    _pendingSeek = null;
    // Native seek completion may restore the pre-seek playing value. A user
    // pause/play made while the seek was pending must take precedence.
    if (restorePlayIntent && controller?.isPlaying() != _shouldPlay) {
      if (_shouldPlay) {
        await controller?.play();
      } else {
        await controller?.pause();
      }
    }
  }

  @override
  Duration? bufferedPosition() {
    return state.bufferPosition;
  }

  @override
  Duration position() {
    return videoController?.videoPlayerController?.value.position ??
        Duration.zero;
  }

  // A decoder can be initialized and still show zero while its resume seek
  // is outstanding. A replacement source must inherit the intended playhead.
  Duration get _resumePosition =>
      _pendingSeek ??
      (_playbackInitialized && !_waitingForInitialSeek
          ? position()
          : _playbackStartAt);

  String _videoTrackToString(BetterPlayerAsmsTrack? track) {
    return '${track?.height}p - ${prettyBytes((track?.bitrate ?? 0).toDouble(), bits: true)}/s';
  }

  String _audioTrackToString(BetterPlayerAsmsAudioTrack track) =>
      watchManifestTrackLabel(track);

  String _subtitleToString(BetterPlayerSubtitlesSource? source) {
    return '${source?.name}';
  }

  bool get _usingSavedRendition =>
      _playbackSourceIndex < _playbackSources.length &&
      _playbackSources[_playbackSourceIndex].playbackCache?['download'] is Map;

  void _clearQualityPreparation() {
    _qualityPreparation = null;
    _qualityMetadata = null;
    _onlineQualitySources = const {};
    _qualityDashSources = const [];
    _nativeDashQuality = null;
    _savedQualitySource = null;
    _qualityFailureFeedback = null;
    _qualityRollbackRefusedNetwork = false;
  }

  Future<bool> _qualityRouteIsCurrent() async {
    final generation = _playbackGeneration;
    final index = _playbackSourceIndex;
    final database = db;
    final route =
        state.video?.playbackConnection ?? state.video?.backendPlayback;
    if (route == null || NetworkProxy.instance.isChanging) return false;
    try {
      final admitted = route.activityRoute != null
          ? route.isAdmitted(database)
          : route.matchesPlaybackConnection(
              database, await database.getCurrentlySelectedServer());
      return identical(database, db) &&
          database.profileId == route.preferredServer.profileId &&
          !NetworkProxy.instance.isChanging &&
          _isCurrentAttempt(generation, index) &&
          admitted;
    } catch (_) {
      return false;
    }
  }

  bool get canPrepareDashQuality =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      videoController?.betterPlayerDataSource?.videoFormat ==
          BetterPlayerVideoFormat.dash;

  List<int>? get _nativeDashHeights {
    final quality = _nativeDashQuality;
    return quality != null &&
            identical(quality.source, videoController?.betterPlayerDataSource)
        ? quality.heights
        : null;
  }

  Future<bool> _prepareDashQuality() async {
    final controller = videoController;
    final source = controller?.betterPlayerDataSource;
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    bool current() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(source, videoController?.betterPlayerDataSource);
    if (source == null || !current()) return false;
    try {
      if (_controllerSetup case final setup?) {
        await Future.any([setup, _setupCancellation.future]);
      }
      if (!current()) return false;
      // The native decoder already has the permitted manifest. Reading its
      // tracks works for a redirected companion without a second HTTP request.
      final heights =
          await controller?.videoPlayerController?.getDashVideoHeights();
      if (!current()) return false;
      if (heights != null) {
        final available = heights.where((height) => height > 0).toSet().toList()
          ..sort((left, right) => right.compareTo(left));
        _nativeDashQuality = (
          source: source,
          heights: [if (available.length > 1) 0, ...available],
        );
      }
      return true;
    } catch (_) {
      return current();
    }
  }

  /// Leave the mounted rendition playing while the quality list is prepared.
  Future<bool> prepareVideoTracks() {
    if (canPrepareDashQuality) return _prepareDashQuality();
    if (!_usingSavedRendition) return Future.value(true);
    final pending = _qualityPreparation;
    if (pending != null) return pending;
    final generation = _playbackGeneration;
    final index = _playbackSourceIndex;
    final video = state.video!;
    bool active() =>
        _isCurrentAttempt(generation, index) && _usingSavedRendition;
    Future<bool> prepare() async {
      try {
        if (!await _qualityRouteIsCurrent() || !active()) return false;
        if (_qualityMetadata != null) return true;
        final refreshed =
            await service.refreshPlaybackVideo(video, isCurrent: active);
        if (!active() || !await _qualityRouteIsCurrent() || !active()) {
          return false;
        }
        final route = refreshed.playbackConnection ?? refreshed.backendPlayback;
        if (refreshed.videoId != video.videoId ||
            route == null ||
            route.server != _playbackServer) {
          return false;
        }
        final sources = _buildPlaybackDataSources(refreshed, _playbackServer!,
            preferDash: false,
            preferProgressiveStartup: false,
            preferredAudioTrack: player.watchAudioPreferenceFor(video)?.trackId,
            lastSubtitle: settings.state.rememberSubtitles
                ? settings.state.lastSubtitles
                : null);
        final choices = <String, BetterPlayerDataSource>{};
        for (final source in sources) {
          final height = videoQualityHeight(_selectedResolution(source) ?? '');
          if (height != null && height > 0) {
            choices.putIfAbsent('${height}p', () => source);
          }
        }
        final dashSources = sources
            .where(
                (source) => source.videoFormat == BetterPlayerVideoFormat.dash)
            .toList();
        final dash = dashSources.firstOrNull;
        if (dash != null) {
          for (final format in refreshed.adaptiveFormats ?? const []) {
            final height = videoQualityHeight(
                format.qualityLabel ?? format.resolution ?? '');
            if (format.type.toLowerCase().startsWith('video/') &&
                height != null &&
                height > 0 &&
                proxiedPlaybackMediaUrl(format.url, _playbackServer!) != null) {
              choices.putIfAbsent('${height}p', () => dash);
            }
          }
        }
        if (choices.isEmpty && dash == null) return false;
        _qualityMetadata = refreshed;
        _onlineQualitySources = choices;
        _qualityDashSources = dashSources;
        return true;
      } catch (_) {
        return false;
      }
    }

    late final Future<bool> result;
    result = prepare().whenComplete(() {
      if (identical(_qualityPreparation, result)) _qualityPreparation = null;
    });
    _qualityPreparation = result;
    return result;
  }

  void _selectPreparedQualitySource(BetterPlayerDataSource source,
      {VoidCallback? onQualityFailure}) {
    // Keep the parent's source/queue occurrence intact. Fresh URLs are decoder
    // metadata only; recovery still refreshes that same admitted occurrence.
    _playbackStartAt = _resumePosition;
    _waitingForInitialSeek = _playbackStartAt > Duration.zero;
    if (_usingSavedRendition) {
      _savedQualitySource = _playbackSources[_playbackSourceIndex];
    }
    _qualityFailureFeedback = onQualityFailure;
    _qualityRollbackRefusedNetwork = false;
    _playbackSources = [
      source,
      if (identical(source, _qualityDashSources.firstOrNull))
        ..._qualityDashSources.skip(1),
      if (!_downloadReuseFailed && _savedQualitySource != null)
        _savedQualitySource!,
      ..._onlineQualitySources.values
          .toSet()
          .where((other) => other.url != source.url)
    ];
    _nextPlaybackGeneration();
    _playbackSourceIndex = 0;
    _playbackInitialized = false;
    _terminalErrorSent = false;
    _sourceFailurePending = false;
    _backendRecoveryPending = false;
    unawaited(setPlaybackScreenAwake(true));
    unawaited(_setupPlaybackSource());
  }

  void _reportQualityFailure() {
    final feedback = _qualityFailureFeedback;
    _qualityFailureFeedback = null;
    try {
      feedback?.call();
    } catch (_) {
      // Feedback is optional; it cannot prevent restoring admitted playback.
    }
  }

  Future<void> _restoreSavedQualitySource(int generation, int index,
      {bool refuseNetwork = false}) async {
    final saved = _savedQualitySource;
    if (saved == null || !_isCurrentAttempt(generation, index)) return;
    _backendRecoveryPending = true;
    final resumeAt = _resumePosition;
    final admitted = await _qualityRouteIsCurrent();
    if (!_isCurrentAttempt(generation, index)) return;
    _backendRecoveryPending = false;
    if (!admitted || _downloadReuseFailed) {
      _emitTerminalPlaybackError();
      return;
    }
    _playbackStartAt = _pendingSeek ?? resumeAt;
    _waitingForInitialSeek = _playbackStartAt > Duration.zero;
    _qualityRollbackRefusedNetwork = refuseNetwork;
    // The chosen online source has already failed. Do not revisit it after a
    // failed rollback; a real local failure follows normal bounded recovery.
    _playbackSources = [saved];
    _nextPlaybackGeneration();
    _playbackSourceIndex = 0;
    _playbackInitialized = false;
    _sourceFailurePending = false;
    _reportQualityFailure();
    await _setupPlaybackSource();
  }

  @override
  List<String> getVideoTracks() {
    if (state.video == null) return [];
    if (_nativeDashHeights case final heights?) {
      return heights.map((height) => '${height}p').toList();
    }
    if (_usingSavedRendition && _qualityMetadata != null) {
      final local = _selectedResolution(_playbackSources[_playbackSourceIndex]);
      return {if (local != null) local, ..._onlineQualitySources.keys}.toList()
        ..sort((a, b) =>
            (videoQualityHeight(b) ?? 0).compareTo(videoQualityHeight(a) ?? 0));
    }
    if (videoController?.betterPlayerAsmsTracks.isNotEmpty ?? false) {
      return videoController?.betterPlayerAsmsTracks
              .map(_videoTrackToString)
              .toList() ??
          [];
    }
    for (final source in _playbackSources) {
      if (source.resolutions != null) {
        return source.resolutions!.keys.toList().reversed.toList();
      }
    }
    return [];
  }

  @override
  int selectedVideoTrack() {
    if (state.video == null) return -1;
    if (_nativeDashHeights case final heights?) {
      return preferredVideoQualityIndex(heights, _videoQuality) ??
          heights.indexOf(0);
    }
    final tracks = getVideoTracks();
    if (videoController?.betterPlayerAsmsTracks.isNotEmpty ?? false) {
      final track = _videoTrackToString(videoController?.betterPlayerAsmsTrack);
      log.fine("Current track: $track");
      final exact = tracks.indexOf(track);
      if (exact >= 0) return exact;
      return preferredVideoQualityIndex(
              videoController!.betterPlayerAsmsTracks
                  .map((t) => t.height)
                  .toList(),
              videoController?.betterPlayerAsmsTrack?.height) ??
          -1;
    }
    return tracks.indexOf(state.selectedNonDashTrack);
  }

  void _clearDiscoveredAudio() {
    if (_discoveredAudio == null) return;
    _discoveredAudio = null;
    watchAudioDiscoveryRevision.value++;
  }

  List<BetterPlayerAsmsAudioTrack> get _nativeAudioTracks =>
      videoController?.betterPlayerAsmsAudioTracks ?? const [];

  bool get watchAudioTracksAreDiscovered =>
      _nativeAudioTracks.length <= 1 && _discoveredAudio != null;

  List<BetterPlayerAsmsAudioTrack> get watchAudioTrackChoices =>
      state.video == null
          ? const []
          : watchAudioTracksAreDiscovered
              ? _discoveredAudio!.tracks
              : _nativeAudioTracks;

  List<BetterPlayerAsmsAudioTrack> get _audioTracks => watchAudioTrackChoices;
  @override
  List<String> getAudioTracks() {
    final labels = _audioTracks.map(_audioTrackToString).toList();
    return [
      for (final (index, label) in labels.indexed)
        if (labels.where((other) => other == label).length > 1)
          '$label (${labels.take(index + 1).where((other) => other == label).length})'
        else
          label,
    ];
  }

  BetterPlayerAsmsAudioTrack? _knownDefaultAudioTrack(
      List<BetterPlayerAsmsAudioTrack> tracks, Video? video) {
    final declared = tracks.where((track) => track.isDefault);
    if (declared.isNotEmpty) return declared.singleOrNull;
    return _metadataDefaultAudioTrack(tracks, video) ??
        defaultWatchManifestTrack(tracks);
  }

  BetterPlayerAsmsAudioTrack? get _defaultAudioTrack =>
      _knownDefaultAudioTrack(_audioTracks, _qualityMetadata ?? state.video);

  BetterPlayerAsmsAudioTrack? get _originalAudioTrack =>
      _audioTracks
          .where((track) => track.isOriginal && track.variant == null)
          .singleOrNull ??
      _audioTracks.where((track) => track.isOriginal).singleOrNull;

  int? _audioTrackIndex(BetterPlayerAsmsAudioTrack? track) {
    final index = _audioTracks.indexWhere((other) => identical(track, other));
    return index < 0 ? null : index;
  }

  int? get defaultWatchAudioTrackIndex => _audioTrackIndex(_defaultAudioTrack);
  int? get originalWatchAudioTrackIndex =>
      _audioTrackIndex(_originalAudioTrack);
  int? get localWatchAudioTrackIndex =>
      player.hasLocalWatchAudioChoice && selectedAudioTrack() >= 0
          ? selectedAudioTrack()
          : null;

  int? get preferredWatchAudioTrackIndex {
    final video = state.video;
    final preference = player.savedWatchAudioTrackId;
    if (video == null || preference == null) return null;
    return _audioTrackIndex(_preferredManifestAudioTrack(
        _qualityMetadata ?? video, _audioTracks, preference, null));
  }

  bool get audioPreferenceUnavailable =>
      player.savedWatchAudioTrackId != null &&
      preferredWatchAudioTrackIndex == null &&
      localWatchAudioTrackIndex == null &&
      _audioTracks.isNotEmpty;

  bool isWatchAudioTrackLocalOnly(int index) {
    final track = _audioTracks.elementAtOrNull(index);
    final video = state.video;
    if (track == null || video == null) return true;
    final id = _watchChoiceForManifestTrack(
        _qualityMetadata ?? video, track, _audioTracks);
    return id == null || watchAudioIsLocalId(id);
  }

  BetterPlayerDataSource? get _audioDiscoveryCandidate {
    if (_playbackOffline ||
        _usingSavedRendition ||
        state.video?.liveNow == true ||
        _playbackOwner == null ||
        _pendingInstanceFallback != null) {
      return null;
    }
    return _playbackSources
        .where((source) =>
            source.videoFormat == BetterPlayerVideoFormat.dash &&
            source.useAsmsAudioTracks != false &&
            source.type == BetterPlayerDataSourceType.network)
        .firstOrNull;
  }

  bool get canCheckOtherAudioTracks =>
      _audioTracks.length <= 1 &&
      _discoveredAudio == null &&
      _audioDiscoveryCandidate != null;

  bool _checkingAudioTracks = false;

  Future<bool> checkOtherAudioTracks() async {
    final alternative = _audioDiscoveryCandidate;
    final video = state.video;
    final server = _playbackServer;
    if (_checkingAudioTracks ||
        !canCheckOtherAudioTracks ||
        alternative == null ||
        video == null ||
        server == null) {
      return false;
    }
    final generation = _playbackGeneration;
    final index = _playbackSourceIndex;
    final owner = _playbackOwner;
    bool active() =>
        _isCurrentAttempt(generation, index) &&
        identical(state.video, video) &&
        owner == _playbackOwner;
    _checkingAudioTracks = true;
    try {
      if (!await _qualityRouteIsCurrent() || !active()) return false;
      String? manifest;
      bool blocked = false;
      final resolved = await service.dashManifestResolver.resolve(
          alternative.url, video.videoId, server,
          requireManifest: true,
          throwRetryable: true,
          hasNativeCompanionContext: alternative.mediaCompanions != null,
          onMediaOriginBlocked: () => blocked = true,
          onManifest: (body) => manifest = body,
          isCurrent: active);
      if (!active() ||
          blocked ||
          resolved == null ||
          manifest == null ||
          !await _qualityRouteIsCurrent() ||
          !active()) {
        return false;
      }
      final parsed = await BetterPlayerAsmsUtils.parseDash(manifest!, resolved);
      if (!active()) return false;
      final tracks = parsed.audios ?? const <BetterPlayerAsmsAudioTrack>[];
      if (tracks.isEmpty) {
        return false;
      }
      final source = alternative.copyWith(
        url: resolved,
        inlineDashManifest: manifest,
        useAsmsAudioTracks: true,
        playbackCache: _isCrossProfileFallback(owner?.route)
            ? null
            : playbackCacheIdentity(
                video: _qualityMetadata ?? video,
                server: server,
                sourceUrl: resolved,
                mediaCompanions: alternative.mediaCompanions != null,
                companionPolicy: _watchCompanionCachePolicy(owner?.route),
                sessionId: alternative.playbackCache?['sessionId'] as String? ??
                    '$generation'),
      );
      _discoveredAudio = (source: source, tracks: List.unmodifiable(tracks));
      watchAudioDiscoveryRevision.value++;
      return true;
    } catch (_) {
      return false;
    } finally {
      _checkingAudioTracks = false;
    }
  }

  BetterPlayerAsmsAudioTrack? _matchingAudioTrack(
      BetterPlayerAsmsAudioTrack? selected,
      List<BetterPlayerAsmsAudioTrack> tracks) {
    if (selected == null) return null;
    return tracks
        .where((track) =>
            identical(track, selected) ||
            (track.id == selected.id &&
                track.adaptationSetId == selected.adaptationSetId &&
                track.language == selected.language &&
                _audioTrackToString(track) == _audioTrackToString(selected)))
        .singleOrNull;
  }

  @override
  int selectedAudioTrack() {
    if (state.video == null) return -1;
    final confirmed = videoController?.betterPlayerAsmsAudioTrack;
    final selected = _matchingAudioTrack(confirmed, _audioTracks);
    return _audioTracks.indexWhere((track) => identical(track, selected));
  }

  bool _isLocalSubtitlePlaybackCurrent(_WatchSubtitlePlayback playback) =>
      !isClosed &&
      !player.isClosed &&
      !player.state.isAudio &&
      !player.state.isClosing &&
      _localSubtitlePlayback == playback &&
      player.playbackPositionGeneration == playback.occurrence &&
      db.profileId == playback.owner.profileId;

  bool get canManageLocalSubtitles {
    final playback = _localSubtitlePlayback;
    return playback != null &&
        _mountedLocalSubtitlePlayback == playback &&
        videoController?.betterPlayerDataSource != null &&
        _isLocalSubtitlePlaybackCurrent(playback);
  }

  String? get localSubtitleName =>
      canManageLocalSubtitles ? _localSubtitleSource?.name : null;

  _WatchLocalSubtitleSource _newLocalSubtitleSource(
    _WatchSubtitlePlayback playback,
    String name, {
    bool selectedByDefault = false,
  }) {
    late final _WatchLocalSubtitleSource source;
    source = _WatchLocalSubtitleSource(
      name,
      () async {
        final text = await _localSubtitles.read(playback.owner);
        if (!identical(source, _localSubtitleSource) ||
            !_isLocalSubtitlePlaybackCurrent(playback)) {
          throw const FormatException('The local subtitle was changed');
        }
        return text;
      },
      selectedByDefault: selectedByDefault,
    );
    return source;
  }

  Future<String?> _readLocalSubtitleName(WatchLocalSubtitleOwner owner) async {
    try {
      return await _localSubtitles.attachment(owner);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<WatchLocalSubtitleResult> pickLocalSubtitle() =>
      _changeLocalSubtitle(picking: true);

  Future<WatchLocalSubtitleResult> removeLocalSubtitle() =>
      _changeLocalSubtitle(picking: false);

  Future<WatchLocalSubtitleResult> _changeLocalSubtitle(
      {required bool picking}) async {
    final playback = _localSubtitlePlayback;
    if (playback == null ||
        !canManageLocalSubtitles ||
        _changingLocalSubtitle) {
      return WatchLocalSubtitleResult.cancelled;
    }
    _changingLocalSubtitle = true;
    WatchLocalSubtitlePick? pick;
    try {
      if (picking) {
        pick = await _localSubtitles.pick(playback.owner);
        if (pick == null || !_isLocalSubtitlePlaybackCurrent(playback)) {
          return WatchLocalSubtitleResult.cancelled;
        }
        await _localSubtitles.save(pick.token);
      } else {
        await _localSubtitles.remove(playback.owner);
      }
      if (!_isLocalSubtitlePlaybackCurrent(playback)) {
        return WatchLocalSubtitleResult.cancelled;
      }

      final previous = _localSubtitleSource;
      final replacement =
          pick == null ? null : _newLocalSubtitleSource(playback, pick.name);
      _localSubtitleSource = replacement;
      final controller = videoController;
      if (controller == null) return WatchLocalSubtitleResult.done;
      final tracks = controller.betterPlayerSubtitlesSourceList;
      tracks.remove(previous);
      if (identical(_failedSubtitle, previous) && previous != null) {
        dismissSubtitleFailure();
      }
      if (replacement != null) {
        tracks.insert(0, replacement);
        await controller.setupSubtitleSource(replacement);
      } else if (previous != null &&
          controller.betterPlayerSubtitlesSource is _WatchLocalSubtitleSource) {
        // A failed replacement can leave the preceding attachment's cues
        // on screen even though the menu already points to the new file.
        final off = tracks
            .where(
                (track) => track.type == BetterPlayerSubtitlesSourceType.none)
            .firstOrNull;
        if (off == null) return WatchLocalSubtitleResult.done;
        _clearingLocalSubtitle = true;
        try {
          await controller.setupSubtitleSource(off);
        } finally {
          _clearingLocalSubtitle = false;
        }
      }
      return WatchLocalSubtitleResult.done;
    } on FormatException {
      return WatchLocalSubtitleResult.invalidFile;
    } on PlatformException catch (error) {
      return switch (error.code) {
        'UNSUPPORTED_SUBTITLE' ||
        'SUBTITLE_TOO_LARGE' =>
          WatchLocalSubtitleResult.invalidFile,
        _ => WatchLocalSubtitleResult.unavailable,
      };
    } on MissingPluginException {
      return WatchLocalSubtitleResult.unavailable;
    } finally {
      if (pick != null) await _localSubtitles.discardPick(pick.token);
      _changingLocalSubtitle = false;
    }
  }

  @override
  List<String> getSubtitles() {
    return videoController?.betterPlayerSubtitlesSourceList
            .map(_subtitleToString)
            .toList() ??
        [];
  }

  bool get hasSubtitleTracks =>
      videoController?.betterPlayerSubtitlesSourceList.any(
        (source) => source.type != BetterPlayerSubtitlesSourceType.none,
      ) ??
      false;

  void _restoreSubtitleTiming(int generation) {
    final videoId = state.offlineVideo?.videoId ?? state.video?.videoId;
    final controller = videoController;
    if (_subtitleTimingPlayback != null ||
        videoId == null ||
        controller == null) {
      return;
    }
    final profileId = db.profileId;
    final saved = db
        .forProfile(profileId)
        .getSettings(_subtitleTimingKey(videoId))
        ?.value;
    _subtitleTimingPlayback = (
      videoId: videoId,
      generation: generation,
      profileId: profileId,
      routeRevision: settings.appCubit.state.routeRevision,
    );
    controller.setSubtitleOffset(
      _boundedSubtitleOffset(int.tryParse(saved ?? '') ?? 0),
    );
  }

  WatchSubtitleTimingTarget? get subtitleTimingTarget {
    final playback = _subtitleTimingPlayback;
    final session = settings.appCubit.state;
    if (playback == null ||
        isClosed ||
        player.isClosed ||
        player.state.isAudio ||
        player.state.isClosing ||
        parentPlaybackGeneration != player.backendPlaybackGeneration ||
        videoController == null ||
        playback.videoId !=
            (state.offlineVideo?.videoId ?? state.video?.videoId) ||
        playback.profileId != db.profileId ||
        playback.profileId != session.profileId ||
        playback.routeRevision != session.routeRevision ||
        session.globalLoading ||
        session.sessionRecoveryRequired) {
      return null;
    }
    // The mounted recording survives an instance switch. Dialogs opened before
    // the switch still carry the prior session revision.
    return (
      videoId: playback.videoId,
      generation: playback.generation,
      profileId: playback.profileId,
      sessionRevision: session.sessionRevision,
    );
  }

  static Duration _boundedSubtitleOffset(int milliseconds) => Duration(
      milliseconds: milliseconds.clamp(-subtitleTimingLimit.inMilliseconds,
          subtitleTimingLimit.inMilliseconds));

  /// Shift captions by [shift], or reset to their authored timing.
  Future<void> adjustSubtitleTiming(WatchSubtitleTimingTarget target,
      {Duration? shift}) {
    // Keep rapid nudges in order, including across dialog reopenings.
    final update = _subtitleTimingUpdate.then((_) async {
      if (subtitleTimingTarget != target) return;
      final database = db.forProfile(target.profileId);
      final key = _subtitleTimingKey(target.videoId);
      final offset = shift == null
          ? Duration.zero
          : _boundedSubtitleOffset(
              (videoController!.subtitleOffset.value + shift).inMilliseconds);
      if (offset == Duration.zero) {
        await database.deleteSetting(key);
      } else {
        await database
            .saveSetting(SettingsValue(key, offset.inMilliseconds.toString()));
      }

      if (subtitleTimingTarget == target) {
        videoController!.setSubtitleOffset(offset);
      }
    });
    _subtitleTimingUpdate = update.then<void>((_) {}, onError: (Object _) {});
    return update;
  }

  @override
  int selectedSubtitle() {
    final controller = videoController;
    final selected = controller?.betterPlayerSubtitlesSource;
    if (controller == null || selected == null) return -1;
    return controller.betterPlayerSubtitlesSourceList.indexOf(selected);
  }

  void _rememberManifestAudio(Video video, BetterPlayerDataSource source,
      {bool selectedByUser = false}) {
    final format = source.videoFormat;
    if (format != BetterPlayerVideoFormat.dash &&
        format != BetterPlayerVideoFormat.hls) {
      return;
    }
    final controller = videoController;
    final track = controller?.betterPlayerAsmsAudioTrack;
    final tracks = controller?.betterPlayerAsmsAudioTracks;
    final choice = track == null || tracks == null
        ? null
        : _watchChoiceForManifestTrack(
            _qualityMetadata ?? video, track, tracks);
    player.rememberWatchManifestAudio(
        video,
        (
          url: source.url,
          dash: format == BetterPlayerVideoFormat.dash,
          inlineDashManifest: source.inlineDashManifest,
          generated: source.inlineDashManifest != null &&
              source.useAsmsAudioTracks == false,
          language: track?.language,
          label: track?.label,
          trackId: choice,
        ),
        selectedByUser: selectedByUser);
  }

  @override
  Future<void> selectAudioTrack(int index) async {
    await chooseWatchAudioTrack(index);
  }

  bool _switchingWatchAudioTrack = false;

  bool get canResetUnlistedWatchAudioPreference {
    final video = state.video;
    final owner = _playbackOwner;
    return video != null &&
        video.musicMetadata == null &&
        video.liveNow != true &&
        video.isUpcoming != true &&
        _audioTracks.isEmpty &&
        !_playbackOffline &&
        _playbackInitialized &&
        !_terminalErrorSent &&
        !_sourceFailurePending &&
        !_backendRecoveryPending &&
        _controllerSetupAttempt == null &&
        videoController?.betterPlayerDataSource != null &&
        _isCurrentAttempt(_playbackGeneration, _playbackSourceIndex) &&
        owner != null &&
        identical(owner.database, db) &&
        owner.queueId == player.state.currentQueueId &&
        owner.route.isAdmitted(db) &&
        player.watchAudioPreferenceFor(video) != null;
  }

  Future<bool> chooseWatchAudioTrack(int? index,
      {bool original = false}) async {
    final controller = videoController;
    final tracks = _audioTracks;
    final video = state.video;
    if (controller == null || video == null || _switchingWatchAudioTrack) {
      return false;
    }
    final selected = original
        ? _originalAudioTrack
        : index == null
            ? _defaultAudioTrack
            : tracks.elementAtOrNull(index);
    if ((index != null || original) && selected == null) return false;
    if (selected != null &&
        watchAudioTracksAreDiscovered &&
        _matchingAudioTrack(selected, _nativeAudioTracks) == null) {
      return _chooseDiscoveredAudioTrack(selected,
          index: index, original: original);
    }
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    bool active() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(controller, videoController) &&
        identical(video, state.video) &&
        (selected == null ||
            _audioTracks.any((track) => identical(track, selected)));
    if (!active()) return false;
    _switchingWatchAudioTrack = true;
    try {
      if (tracks.isEmpty) {
        if (!canResetUnlistedWatchAudioPreference) return false;
        // Clearing the saved preference is possible even when the mounted
        // recording does not expose a switchable audio group.
        final server = _playbackServer!;
        final progressiveUrl =
            player.watchAudioPreferenceFor(video)?.progressiveUrl;
        await player.saveWatchAudioChoice(video, null);
        if (!active()) return false;
        if (progressiveUrl != null) {
          player.rememberWatchProgressiveAudio(
              video,
              progressiveUrl,
              watchAudioTrackIdForProgressiveUrl(
                  _qualityMetadata ?? video, server, progressiveUrl));
        }
        return true;
      }
      if (_controllerSetupAttempt != null) {
        controller.videoPlayerController?.cancelPendingStartupPlay();
      }
      final applied = selected == null
          ? await controller.resetAudioTrack()
          : await controller.setAudioTrack(selected);
      if (!active() || !applied) return false;
      final choice = selected == null
          ? null
          : _watchChoiceForManifestTrack(
              _qualityMetadata ?? video, selected, tracks);
      if (original ||
          index == null ||
          (choice != null && !watchAudioIsLocalId(choice))) {
        await player.saveWatchAudioChoice(
            video,
            original
                ? watchOriginalAudioPreference
                : index == null
                    ? null
                    : choice,
            label: selected == null ? null : _audioTrackToString(selected));
      }
      if (!active()) return false;
      if (sourceIndex >= 0 && sourceIndex < _playbackSources.length) {
        _rememberManifestAudio(video, _playbackSources[sourceIndex],
            selectedByUser: index != null && !original);
      }
      return true;
    } finally {
      _switchingWatchAudioTrack = false;
    }
  }

  Future<bool> _chooseDiscoveredAudioTrack(BetterPlayerAsmsAudioTrack selected,
      {required int? index, required bool original}) async {
    final discovered = _discoveredAudio;
    final video = state.video;
    final controller = videoController;
    final oldSources = _playbackSources;
    final oldIndex = _playbackSourceIndex;
    final oldGeneration = _playbackGeneration;
    if (discovered == null ||
        video == null ||
        controller == null ||
        !discovered.tracks.any((track) => identical(track, selected))) {
      return false;
    }
    _switchingWatchAudioTrack = true;
    try {
      if (!await _qualityRouteIsCurrent() ||
          !_isCurrentAttempt(oldGeneration, oldIndex) ||
          discovered != _discoveredAudio) {
        return false;
      }
      final resumeAt = _resumePosition;
      final previousDisqualified = _instanceFallbackDisqualified;
      final previousRetryable = _sourceInstanceRetryable;
      final previousMediaFailure = _lastMediaHttpFailure;
      _playbackStartAt = resumeAt;
      _waitingForInitialSeek = resumeAt > Duration.zero;
      final trialGeneration = _nextPlaybackGeneration();
      _audioSourceTrialGeneration = trialGeneration;
      _audioSourceTrialTarget = selected;
      _audioSourceTrialFailed = false;
      _playbackSources = [discovered.source];
      _playbackSourceIndex = 0;
      _playbackInitialized = false;
      _terminalErrorSent = false;
      _sourceFailurePending = false;
      _backendRecoveryPending = false;
      bool active() =>
          _isCurrentAttempt(trialGeneration, 0) &&
          identical(videoController, controller) &&
          identical(state.video, video);
      bool confirmed = false;
      BetterPlayerAsmsAudioTrack? actual;
      try {
        await _setupPlaybackSource();
        if (!active()) return false;
        actual = _matchingAudioTrack(selected, _nativeAudioTracks);
        if (!_audioSourceTrialFailed &&
            _playbackInitialized &&
            actual != null &&
            controller.videoPlayerController?.value.hasError == false) {
          confirmed = await controller.setAudioTrack(actual);
        }
      } catch (_) {
        confirmed = false;
      }
      if (!active()) return false;
      confirmed = confirmed &&
          !_audioSourceTrialFailed &&
          identical(controller.betterPlayerAsmsAudioTrack, actual);
      // Only the user's explicit choice can commit the new source or alter
      // preference/history. A failed attempt restores the last working input.
      _audioSourceTrialGeneration = null;
      _audioSourceTrialTarget = null;
      _audioSourceTrialFailed = false;
      if (!confirmed || actual == null) {
        if (!await _qualityRouteIsCurrent() || !active()) return false;
        _playbackStartAt = _pendingSeek ?? resumeAt;
        _waitingForInitialSeek = _playbackStartAt > Duration.zero;
        _playbackSources = oldSources;
        _playbackSourceIndex = oldIndex;
        _nextPlaybackGeneration();
        _playbackInitialized = false;
        _terminalErrorSent = false;
        _sourceFailurePending = false;
        _backendRecoveryPending = false;
        _instanceFallbackDisqualified = previousDisqualified;
        _sourceInstanceRetryable = previousRetryable;
        _lastMediaHttpFailure = previousMediaFailure;
        await _setupPlaybackSource();
        return false;
      }
      _playbackSources = [
        discovered.source,
        ...oldSources.where((source) => !identical(source, discovered.source)),
      ];
      final choice = _watchChoiceForManifestTrack(
          _qualityMetadata ?? video, actual, _nativeAudioTracks);
      if (original ||
          index == null ||
          (choice != null && !watchAudioIsLocalId(choice))) {
        await player.saveWatchAudioChoice(
            video,
            original
                ? watchOriginalAudioPreference
                : index == null
                    ? null
                    : choice,
            label: _audioTrackToString(actual));
      }
      if (!active()) return false;
      _rememberManifestAudio(video, discovered.source,
          selectedByUser: index != null && !original);
      if (_shouldPlay) {
        await controller.play();
      } else {
        await controller.pause();
      }
      return active();
    } finally {
      if (_audioSourceTrialGeneration == _playbackGeneration) {
        _audioSourceTrialGeneration = null;
        _audioSourceTrialTarget = null;
        _audioSourceTrialFailed = false;
      }
      _switchingWatchAudioTrack = false;
    }
  }

  BetterPlayerAsmsAudioTrack? _preferredManifestAudioTrack(
      Video metadata,
      List<BetterPlayerAsmsAudioTrack> tracks,
      String? preference,
      WatchManifestSource? previous) {
    if (preference == watchOriginalAudioPreference) {
      return tracks
              .where((track) => track.isOriginal && track.variant == null)
              .singleOrNull ??
          tracks.where((track) => track.isOriginal).singleOrNull;
    }
    if (preference != null) {
      final exact = tracks.where((track) =>
          _watchChoiceForManifestTrack(metadata, track, tracks) == preference);
      if (exact.length == 1) return exact.single;
    }

    final samePrevious = previous != null &&
        (preference == null || previous.trackId == preference);
    final language = watchAudioLanguage(preference) ??
        (samePrevious ? watchAudioLanguage(previous.language) : null);
    if (language == null) return null;
    final candidates =
        tracks.where((track) => watchAudioLanguage(track.language) == language);
    final savedLabel =
        preference != null && preference == player.savedWatchAudioTrackId
            ? player.savedWatchAudioLabel
            : null;
    final label = (savedLabel?.isNotEmpty == true
            ? savedLabel
            : samePrevious
                ? previous.label
                : null)
        ?.trim()
        .toLowerCase();
    if (label != null && label.isNotEmpty) {
      final matching = candidates.where((track) =>
          track.label?.trim().toLowerCase() == label ||
          _audioTrackToString(track).toLowerCase() == label);
      if (matching.length == 1) return matching.single;
      // A labeled, unidentifiable track belongs to the exact former manifest.
      // Do not substitute another variant of that language.
      if (preference == null) return null;
    }
    if (preference?.contains('.') != true && candidates.length == 1) {
      return candidates.single;
    }
    return null;
  }

  BetterPlayerAsmsAudioTrack? _metadataDefaultAudioTrack(
      List<BetterPlayerAsmsAudioTrack> tracks, Video? video) {
    if (video == null) return null;
    final defaults = {
      for (final format in video.adaptiveFormats ?? const [])
        if (format.audioTrack?.audioIsDefault == true) format.audioTrack!.id,
      for (final format in video.formatStreams ?? const [])
        if (format.audioTrack?.audioIsDefault == true) format.audioTrack!.id,
    };
    final id = defaults.singleOrNull;
    if (id == null) return null;
    return tracks
        .where(
            (track) => _watchChoiceForManifestTrack(video, track, tracks) == id)
        .singleOrNull;
  }

  String? _watchChoiceForManifestTrack(
      Video metadata,
      BetterPlayerAsmsAudioTrack selected,
      List<BetterPlayerAsmsAudioTrack> tracks) {
    final language = watchAudioLanguage(selected.language);
    if (language == null) return null;
    final advertised = [
      for (final format in metadata.adaptiveFormats ?? const [])
        if (format.type.startsWith('audio/')) format.audioTrack,
      for (final format in metadata.formatStreams ?? const [])
        if (!format.isLegacyHd720) format.audioTrack,
    ].whereType<AudioTrack>();
    final label = selected.label?.trim().toLowerCase();
    final siblings =
        tracks.where((track) => watchAudioLanguage(track.language) == language);
    if (siblings
            .where((track) => track.label?.trim().toLowerCase() == label)
            .length !=
        1) {
      return watchManifestTrackId(selected, tracks);
    }
    final labeled = {
      for (final track in advertised)
        if (watchAudioLanguage(track.id) == null ||
            watchAudioLanguage(track.id) == language)
          if (track.displayName.trim().toLowerCase() == label ||
              track.id.trim().toLowerCase() == label)
            track.id.trim(),
    };
    // Manifest track indexes are local to this source. Map a named variant
    // exactly, or keep the language if the manifest only identifies a language.
    if (labeled.isNotEmpty) return labeled.singleOrNull;
    if (siblings.length != 1) return watchManifestTrackId(selected, tracks);
    final ids = {
      for (final track in advertised)
        if (watchAudioLanguage(track.id) == language) track.id.trim()
    };
    if (ids.isEmpty) return watchManifestTrackId(selected, tracks);
    if (label != null && label.isNotEmpty && label != language) return null;
    return ids.singleOrNull;
  }

  @override
  selectSubtitle(int index) {
    final tracks = videoController?.betterPlayerSubtitlesSourceList;
    if (tracks == null || index < 0 || index >= tracks.length) return;
    dismissSubtitleFailure();
    videoController?.setupSubtitleSource(tracks[index]);
  }

  void dismissSubtitleFailure() {
    _failedSubtitle = null;
    if (!isClosed) emit(state.copyWith(subtitleFailed: false));
  }

  Future<void> retrySubtitles() async {
    final source = _failedSubtitle;
    dismissSubtitleFailure();
    if (source != null) await videoController?.setupSubtitleSource(source);
  }

  @override
  Future<void> selectVideoTrack(int index,
      {VoidCallback? onQualityFailure}) async {
    final tracks = getVideoTracks();
    if (index < 0 || index >= tracks.length) return;
    if (_nativeDashHeights case final heights?) {
      final height = heights[index];
      final generation = _playbackGeneration;
      final sourceIndex = _playbackSourceIndex;
      if (!_isCurrentAttempt(generation, sourceIndex)) return;
      final applied = await videoController?.videoPlayerController
          ?.selectDashVideoHeight(height);
      if (!_isCurrentAttempt(generation, sourceIndex)) return;
      if (applied == true) {
        await _rememberVideoQuality(height);
      } else {
        onQualityFailure?.call();
      }
      return;
    }
    if (_usingSavedRendition && _qualityMetadata != null) {
      final track = tracks[index];
      final local = _selectedResolution(_playbackSources[_playbackSourceIndex]);
      if (videoQualityHeight(track) == videoQualityHeight(local ?? '')) return;
      final source = _onlineQualitySources[track];
      final generation = _playbackGeneration;
      if (source == null ||
          !await _qualityRouteIsCurrent() ||
          generation != _playbackGeneration) {
        return;
      }
      final height = videoQualityHeight(track);
      _videoQuality = height;
      _selectPreparedQualitySource(source, onQualityFailure: onQualityFailure);
      await _rememberVideoQuality(height);
      return;
    }
    if (videoController?.betterPlayerAsmsTracks.isNotEmpty ?? false) {
      final betterPlayerAsmsTrack =
          videoController?.betterPlayerAsmsTracks[index];
      if (betterPlayerAsmsTrack != null) {
        videoController?.setTrack(betterPlayerAsmsTrack);
        await _rememberVideoQuality(betterPlayerAsmsTrack.height);
      }
      return;
    }
    final track = tracks[index];
    final selectedUrl =
        videoController?.betterPlayerDataSource?.resolutions?[track];
    final sourceIndex = _playbackSources.indexWhere((source) =>
        selectedUrl != null
            ? source.url == selectedUrl
            : _selectedResolution(source) == track);
    if (sourceIndex < 0) return;
    // river_player's setResolution snapshots play intent before awaiting the
    // new source. Use our setup path so a later pause or focus loss wins.
    _playbackStartAt = _resumePosition;
    _waitingForInitialSeek = _playbackStartAt > Duration.zero;
    _nextPlaybackGeneration();
    _playbackSourceIndex = sourceIndex;
    _playbackInitialized = false;
    _terminalErrorSent = false;
    _sourceFailurePending = false;
    _backendRecoveryPending = false;
    unawaited(setPlaybackScreenAwake(true));
    unawaited(_setupPlaybackSource());
    await _rememberVideoQuality(videoQualityHeight(track));
  }

  Future<void> _rememberVideoQuality(int? height) async {
    if (height == null || height < 0 || height > 16384) return;
    _videoQuality = height;
    if (settings.state.rememberVideoQuality) {
      await settings.setLastVideoQuality(height);
    }
  }

  @override
  bool isMuted() {
    return videoController?.videoPlayerController?.value.volume == 0;
  }

  @override
  void toggleVolume(bool soundOn) {
    videoController?.setVolume(soundOn ? player.desktopVolume.value : 0);
  }

  Future<void> _applyDesktopVolume() async {
    final controller = videoController;
    if (controller?.videoPlayerController?.value.initialized != true) return;
    await controller!
        .setVolume(player.state.muted ? 0 : player.desktopVolume.value);
  }

  void _refreshDesktopVolume() {
    unawaited(_applyDesktopVolume().catchError((Object error) {
      log.fine('Could not set playback volume (${error.runtimeType})');
    }));
  }

  /// Plays backward while held, then continues from the displayed position.
  ({VoidCallback release, VoidCallback cancel})? startRewindHold(
      {required double rate, VoidCallback? onEnded}) {
    final controller = videoController;
    final decoder = controller?.videoPlayerController;
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    final start = position();
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        controller == null ||
        decoder == null ||
        !_playbackInitialized ||
        !_isCurrentAttempt(generation, sourceIndex) ||
        _terminalErrorSent ||
        _backendRecoveryPending ||
        _waitingForInitialSeek ||
        _pendingSeek != null ||
        _endSpeedBoost != null ||
        _cancelRewindHold != null ||
        !_shouldPlay ||
        !decoder.value.isPlaying ||
        decoder.value.isLiveStream ||
        (decoder.value.duration ?? Duration.zero) <= Duration.zero ||
        start <= Duration.zero ||
        !rate.isFinite ||
        rate < 1 ||
        rate > 4) {
      return null;
    }

    return _startNativeRewindHold(controller, rate, onEnded);
  }

  ({VoidCallback release, VoidCallback cancel}) _startNativeRewindHold(
      BetterPlayerController controller, double rate, VoidCallback? onEnded) {
    final generation = _playbackGeneration;
    final seekRevision = _seekRevision;
    late final VoidCallback cancel;
    bool ownsHold() => identical(_cancelRewindHold, cancel);

    void finish(
        {required bool resume,
        bool commitTarget = false,
        bool stopNative = true}) {
      if (!ownsHold()) return;
      _cancelRewindHold = null;
      _nativeRewindActive = false;
      if (stopNative) {
        unawaited(() async {
          try {
            final position = await controller.stopReversePlayback(
                resume: resume, commitTarget: commitTarget);
            if (position != null &&
                !isClosed &&
                generation == _playbackGeneration &&
                seekRevision == _seekRevision &&
                identical(videoController, controller) &&
                _cancelRewindHold == null) {
              player.reportVideoRewindPosition(position);
            }
          } on PlatformException catch (error) {
            log.fine('Could not finish reverse playback (${error.code})');
          }
        }());
      }
      onEnded?.call();
    }

    cancel = () => finish(resume: false);
    _cancelRewindHold = cancel;
    player.invalidateSponsorReplay();
    unawaited(() async {
      try {
        final started = await controller.startReversePlayback(rate,
            playAudio: settings.state.videoRewindAudio);
        if (!ownsHold()) return;
        if (started) {
          _nativeRewindActive = true;
        } else {
          finish(resume: false, stopNative: false);
        }
      } on PlatformException catch (error) {
        log.fine('Could not start reverse playback (${error.code})');
        finish(resume: true);
      }
    }());
    return (
      release: () => finish(resume: _shouldPlay, commitTarget: true),
      cancel: () => finish(resume: _shouldPlay),
    );
  }

  /// Plays at 2× until the returned callback is called or playback changes.
  VoidCallback? startSpeedBoost({VoidCallback? onEnded}) {
    final decoder = videoController?.videoPlayerController;
    if (decoder == null ||
        !_playbackInitialized ||
        !isPlaying() ||
        _cancelRewindHold != null ||
        _endSpeedBoost != null ||
        _terminalErrorSent ||
        _backendRecoveryPending ||
        !_isCurrentAttempt(_playbackGeneration, _playbackSourceIndex)) {
      return null;
    }

    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    Future<void> apply(double? speed, {VoidCallback? onRejected}) async {
      final revision = _speedSelectionRevision;
      try {
        await decoder.setTemporarySpeed(speed);
      } catch (error) {
        if (speed == null &&
            revision == _speedSelectionRevision &&
            _isCurrentAttempt(generation, sourceIndex) &&
            identical(videoController?.videoPlayerController, decoder) &&
            decoder.value.speed != _playbackSpeed) {
          _playbackSpeed = decoder.value.speed;
          player.rememberPlaybackTuning(
              _playbackOffline ? state.offlineVideo : state.video,
              speed: _playbackSpeed);
          super.setSpeed(_playbackSpeed);
        }
        log.fine(
            'Could not apply temporary playback speed (${error.runtimeType})');
        onRejected?.call();
      }
    }

    void end() {
      if (!identical(_endSpeedBoost, end)) return;
      _endSpeedBoost = null;
      unawaited(apply(null));
      onEnded?.call();
    }

    _endSpeedBoost = end;
    unawaited(apply(2, onRejected: end));
    return end;
  }

  @override
  Future<void> setSpeed(double d) async {
    if (isClosed || player.state.isAudio || !d.isFinite || d <= 0 || d > 10) {
      return;
    }
    _pendingPlaybackSpeed = d;
    if (_controllerSetupAttempt != null) {
      videoController?.videoPlayerController?.cancelPendingStartupPlay();
    }
    final revision = ++_speedSelectionRevision;
    final controller = videoController;
    if (controller == null ||
        !_playbackInitialized ||
        _initialSpeedApplication != null) {
      // Preserve the selection during setup and when handing off to audio.
      super.setSpeed(d);
      return;
    }
    await _applyPlaybackSpeed(controller, d, revision: revision);
  }

  Future<void> _restorePlaybackSpeed(BetterPlayerController controller) async {
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    bool current() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(videoController, controller);

    await _applyPlaybackSpeed(controller, _playbackSpeed);
    while (current() && _pendingPlaybackSpeed != null) {
      await _applyPlaybackSpeed(controller, _pendingPlaybackSpeed!,
          revision: _speedSelectionRevision);
    }
    if (current()) _initialSpeedApplication = null;
  }

  Future<void> _applyPlaybackSpeed(
      BetterPlayerController controller, double speed,
      {int? revision}) async {
    final decoder = controller.videoPlayerController;
    if (decoder == null) return;
    final generation = _playbackGeneration;
    final sourceIndex = _playbackSourceIndex;
    bool current() =>
        _isCurrentAttempt(generation, sourceIndex) &&
        identical(videoController, controller);

    try {
      if (!current()) return;
      await decoder.setSpeed(speed);
      if (!current()) return;
      _playbackSpeed = speed;
      if (revision != null) {
        player.rememberPlaybackTuning(
            _playbackOffline ? state.offlineVideo : state.video,
            speed: speed);
      }
    } catch (error) {
      log.fine('Could not apply playback speed (${error.runtimeType})');
      if (!current()) return;
      if (revision == null) {
        // A reused native decoder may still be running at the previous
        // source's rate. Explicitly restore the default after a rejected rate.
        try {
          await decoder.setSpeed(1);
        } catch (error) {
          log.fine(
              'Could not restore default playback speed (${error.runtimeType})');
        }
        if (!current()) return;
        _playbackSpeed = decoder.value.speed;
      }
    }
    if (revision == _speedSelectionRevision) _pendingPlaybackSpeed = null;
    if (_pendingPlaybackSpeed == null) super.setSpeed(_playbackSpeed);
  }

  @override
  void setPitchSemitones(int semitones) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_controllerSetupAttempt != null) {
      videoController?.videoPlayerController?.cancelPendingStartupPlay();
    }
    _playbackPitchSemitones = clampPitchSemitones(semitones);
    player.rememberPlaybackTuning(state.video ?? state.offlineVideo,
        pitch: _playbackPitchSemitones);
    // A loading/recovering player can exist before its native controller does.
    // Keep the choice now; initialization applies it once the decoder exists.
    if (videoController?.videoPlayerController != null) {
      videoController
          ?.setPitch(pitchFactorForSemitones(_playbackPitchSemitones));
    }
    player.setEvent(MediaEvent<int>(
        state: MediaState.ready,
        type: MediaEventType.pitchChanged,
        value: _playbackPitchSemitones));
  }

  @override
  int getPitchSemitones() => _playbackPitchSemitones;

  @override
  double getSpeed() {
    return videoController?.videoPlayerController?.value.speed ?? 1;
  }

  @override
  bool hasDashToggle() {
    return state.video != null;
  }

  @override
  bool isUsingDash() {
    final format = videoController?.betterPlayerDataSource?.videoFormat;
    if (format == BetterPlayerVideoFormat.dash) return true;
    // A failed DASH source can leave progressive playback active even while
    // DASH remains the preference. Reflect that fallback so the toggle retries
    // adaptive playback instead of silently disabling it for later videos.
    if (format == BetterPlayerVideoFormat.other) return false;
    return settings.state.useDash;
  }

  @override
  Duration? get mountedDuration => player.duration;

  @override
  Duration duration() {
    return videoController?.videoPlayerController?.value.duration ??
        const Duration(milliseconds: 1);
  }

  @override
  double getAspectRatio() {
    final size = videoController?.videoPlayerController?.value.size;
    if (size == null || size.isEmpty) return 16 / 9;
    final ratio = size.aspectRatio;
    return ratio.isFinite && ratio > 0 ? ratio : 16 / 9;
  }

  @override
  void onEnterFullScreen() {
    videoController?.setOverriddenAspectRatio(getAspectRatio());
  }

  @override
  void onExitFullScreen() {
    videoController?.setOverriddenAspectRatio(16 / 9);
  }
}

@freezed
sealed class VideoPlayerState extends MediaPlayerState with _$VideoPlayerState {
  const factory VideoPlayerState(
      {required ColorScheme colors,
      required Color overFlowTextColor,
      required GlobalKey key,
      Duration? startAt,
      @Default("") String selectedNonDashTrack,
      @Default(Duration.zero) Duration? bufferPosition,
      @Default(false) bool subtitleFailed,
      Video? video,
      DownloadedVideo? offlineVideo,
      bool? playNow,
      bool? disableControls}) = _VideoPlayerState;

  const VideoPlayerState._();
}
