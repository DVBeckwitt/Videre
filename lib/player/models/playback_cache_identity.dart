import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../network/youtube_privacy.dart';
import '../../network/gateway_context.dart';
import '../../network/media_companion.dart';
import '../../settings/models/db/server.dart';
import '../../videos/models/adaptive_format.dart';
import '../../videos/models/video.dart';
import '../media_source.dart';

enum PlaybackCacheCompanionPolicy {
  /// File provenance and existing offline selections keep their byte identity.
  unchanged,

  /// Streaming lookups isolate the selected companion's cached bytes.
  scoped,

  /// A switch or retry opens the stream directly from the network.
  refresh,
}

/// Shared only while building the fallback sources of one playback plan.
/// The selected URL, route grants and Music opening still need per-source
/// checks. Alternate uploads have source-dependent muxed entries.
final class PlaybackCacheBatch {
  ({
    Video video,
    Server server,
    int? companion,
    String sessionId,
    Map<String, Map<String, Object?>> resources,
  })? _index;
}

/// Transient source metadata for the native playback cache, never HTTP headers.
///
/// Only native hashed keys may be persisted. Resource URLs retain their exact
/// signed spelling for matching the admitted media, and must not be stored in
/// the cache index. Missing immutable byte identity deliberately prevents reuse
/// across sessions, even when the content ID or format appears unchanged.
Map<String, Object?>? playbackCacheIdentity({
  required Video video,
  required Server server,
  required String sourceUrl,
  required String sessionId,
  bool mediaCompanions = false,
  bool alternateMusicUpload = false,
  AdaptiveFormat? progressiveMusicAudio,
  String? preferredMusicAudio,
  Video? openingFor,
  PlaybackCacheBatch? batch,
  PlaybackCacheCompanionPolicy companionPolicy =
      PlaybackCacheCompanionPolicy.unchanged,
}) {
  final networkOnly = companionPolicy == PlaybackCacheCompanionPolicy.refresh &&
      isChocolateMooInstance(server);
  final companion = companionPolicy == PlaybackCacheCompanionPolicy.unchanged
      ? null
      : selectedChocolateMooCompanion(server);
  final serverUrl = parseMediaUrl(server.url);
  final admittedSource = alternateMusicUpload
      ? alternateMusicAudioUrl(sourceUrl, server)
      : mediaCompanions
          ? validatedPlaybackMediaUrl(sourceUrl, server)
          : validatedMediaUrl(sourceUrl, server);
  if (video.liveNow == true ||
      (alternateMusicUpload && mediaCompanions) ||
      video.videoId.isEmpty ||
      video.videoId.length > 4096 ||
      sessionId.isEmpty ||
      sessionId.length > 4096 ||
      server.profileId.isEmpty ||
      server.profileId.length > 4096 ||
      server.accountId.isEmpty ||
      server.accountId.length > 4096 ||
      serverUrl == null ||
      admittedSource == null ||
      admittedSource.length > 32768 ||
      isOfficialYoutubeUrl(Uri.parse(serverUrl))) {
    return null;
  }

  String? admit(String? candidate, {bool adaptive = false}) {
    if (alternateMusicUpload) {
      return candidate == null || adaptive
          ? null
          : alternateMusicAudioUrl(candidate, server);
    }
    final parsed = resolveMediaReference(candidate, server);
    return parsed == null
        ? null
        : validatedMediaUrl(
            proxyMediaUrl(parsed, server, adaptive: adaptive), server);
  }

  final manifests = {
    if (video.dashUrl != null) admit(video.dashUrl, adaptive: true),
    if (video.hlsUrl != null) admit(video.hlsUrl, adaptive: true),
  }..remove(null);
  final index = alternateMusicUpload ? null : batch?._index;
  final cached = index != null &&
          identical(index.video, video) &&
          identical(index.server, server) &&
          index.companion == companion &&
          index.sessionId == sessionId
      ? index.resources
      : null;
  final resources = cached ?? <String, Map<String, Object?>>{};

  Map<String, Object?> sessionResource(String url) => {
        'url': url,
        'key': jsonEncode([
          'session',
          sessionId,
          if (companion != null) companion,
          _digest(url),
        ]),
        'persistent': false,
        'manifest': manifests.contains(url) || _isManifestUrl(url),
      };

  void add(String? url, String? representation) {
    // Reserve one entry for the selected source. A large remote format list
    // cannot exceed the native DTO's bounded resource table.
    if (url == null ||
        url.length > 32768 ||
        (resources.length >= 511 && !resources.containsKey(url))) {
      return;
    }
    late final fallback = sessionResource(url);
    final resource =
        representation == null || manifests.contains(url) || _isManifestUrl(url)
            ? fallback
            : <String, Object?>{
                'url': url,
                'key': representation,
                'persistent': true,
                'manifest': false,
              };
    final previous = resources[url];
    // A URL described as two incompatible representations cannot safely inherit
    // either persistent identity. Exact session URL identity remains usable.
    resources[url] = previous != null && previous['key'] != resource['key']
        ? fallback
        : resource;
  }

  if (cached == null) {
    for (final format in video.adaptiveFormats ?? const []) {
      if (alternateMusicUpload &&
          !format.type.trim().toLowerCase().startsWith('audio/')) {
        continue;
      }
      final url = admit(format.url);
      if (url == null) continue;
      add(
          url,
          _representationKey(
              url: url,
              itag: format.itag,
              clen: format.clen,
              lmt: format.lmt,
              type: format.type,
              audioTrack: format.audioTrack?.id,
              companion: companion));
    }
    for (final format in video.formatStreams ?? const []) {
      final url = admit(format.url);
      if (url == null ||
          alternateMusicUpload &&
              (url != admittedSource || format.isLegacyHd720)) {
        continue;
      }
      final query = _query(url) ?? const <String, List<String>>{};
      add(
          url,
          _representationKey(
              url: url,
              itag: format.itag,
              clen: _single(query, 'clen'),
              lmt: _single(query, 'lmt'),
              type: format.type,
              audioTrack: format.audioTrack?.id,
              companion: companion));
    }
    if (batch != null && !alternateMusicUpload) {
      batch._index = (
        video: video,
        server: server,
        companion: companion,
        sessionId: sessionId,
        resources: resources
      );
    }
  }
  if (alternateMusicUpload && !resources.containsKey(admittedSource)) {
    return null;
  }
  // Unknown URLs on one rendition must not enter another rendition's table.
  final selected = resources[admittedSource] ?? sessionResource(admittedSource);

  final music = openingFor?.musicMetadata ?? video.musicMetadata;
  final seconds = video.lengthSeconds;
  final byteLength = int.tryParse(progressiveMusicAudio?.clen ?? '');
  final mime =
      progressiveMusicAudio?.type.split(';').first.trim().toLowerCase();
  final canPrepareOpening = !networkOnly &&
      !mediaCompanions &&
      video.isUpcoming != true &&
      music != null &&
      progressiveMusicAudio != null &&
      mime != null &&
      mime.startsWith('audio/') &&
      !mime.toLowerCase().contains('mpegurl') &&
      admit(progressiveMusicAudio.url) == admittedSource &&
      selected['manifest'] == false;
  final musicSong = canPrepareOpening &&
          !alternateMusicUpload &&
          openingFor == null &&
          RegExp(r'^[a-zA-Z0-9_-]{1,128}$').stringMatch(video.videoId) ==
              video.videoId &&
          music.title.trim().isNotEmpty &&
          seconds != null &&
          seconds > 0 &&
          byteLength != null &&
          byteLength > 0 &&
          const {'audio/mp4', 'audio/webm', 'audio/mpeg'}.contains(mime) &&
          selected['persistent'] == true
      ? {
          'title': music.title,
          'artist': music.artist,
          'lengthSeconds': seconds,
          'byteLength': byteLength,
          if (video.canRoutePublicly && preferredMusicAudio != null)
            'preference': preferredMusicAudio,
        }
      : null;

  return {
    'version': 1,
    'profileId': server.profileId,
    'accountId': server.accountId,
    'origin': Uri.parse(serverUrl).origin,
    'contentId': video.videoId,
    'sessionId': sessionId,
    if (networkOnly) 'networkOnly': true,
    // Unknown adaptive children are cacheable only with explicit VOD metadata.
    // A missing live flag is not evidence that a dynamic manifest is static.
    'adaptiveVod': !alternateMusicUpload && video.liveNow == false,
    // Alternate bytes are keyed to their actual upload. A speculative
    // opening never certifies the queued recording in the offline catalog.
    if (musicSong != null)
      'musicSong': musicSong
    else if (canPrepareOpening)
      'musicOpening': {
        if (byteLength != null && byteLength > 0) 'byteLength': byteLength,
      },
    if (GatewayRequestContext.forAccount(
            server.profileId, server.accountId, server.url)
        case final context?)
      'gatewayContext': context.encoded,
    'resources': [
      selected,
      ...resources.entries
          .where((entry) => entry.key != admittedSource)
          .take(511)
          .map((entry) => entry.value)
    ],
  };
}

String? _representationKey({
  required String url,
  required String itag,
  required String? clen,
  required String? lmt,
  required String type,
  String? audioTrack,
  required int? companion,
}) {
  final format = _positiveInteger(itag);
  final length = _positiveInteger(clen);
  final modified = _positiveInteger(lmt);
  if (format == null ||
      length == null ||
      modified == null ||
      type.isEmpty ||
      type.length > 256) {
    return null;
  }
  final query = _query(url, includePlaybackPath: true);
  if (query == null) return null;
  // A partial URL has a different byte-zero from the complete representation.
  // Treat it conservatively until a segment-aware identity is explicitly given.
  if (query.keys.any((name) => const {
        'range',
        'sq',
        'segment',
        'segment_index',
        'start',
        'end',
      }.contains(name.toLowerCase()))) {
    return null;
  }
  for (final field in [
    ('itag', format),
    ('clen', length),
    ('lmt', modified),
  ]) {
    if (query.containsKey(field.$1) &&
        _positiveInteger(_single(query, field.$1)) != field.$2) {
      return null;
    }
  }
  // Language/track dimensions can appear in an Invidious URL even when its
  // parsed metadata omitted audioTrack. Hash only these known dimensions, never
  // a signature or arbitrary query, into the immutable representation identity.
  final trackDimensions = <String, List<String>>{};
  for (final name in const [
    'audio_track_id',
    'audioTrackId',
    'lang',
    'language',
    'track',
    'track_id',
    'xtags',
  ]) {
    final values = query[name];
    if (values != null) trackDimensions[name] = values;
  }
  // Keep the native representation schema unchanged. An explicitly routed
  // stream must not share a cache entry with another companion or a legacy
  // entry created before the route was included in the key.
  final dimensions =
      companion == null ? trackDimensions : [companion, trackDimensions];
  return jsonEncode([
    'representation',
    format,
    length,
    modified,
    _digest(type),
    audioTrack == null ? null : _digest(audioTrack),
    _digest(jsonEncode(dimensions)),
  ]);
}

String? _single(Map<String, List<String>> query, String name) {
  final values = query[name];
  return values?.length == 1 ? values!.single : null;
}

final _rawMimePair = RegExp(r'/mime/(\w+)/(\w+)');

Map<String, List<String>>? _query(String value,
    {bool includePlaybackPath = false}) {
  try {
    final uri = Uri.parse(value);
    final query = uri.queryParametersAll;
    if (!includePlaybackPath || !uri.pathSegments.contains('videoplayback')) {
      return query;
    }
    // Invidious also accepts /videoplayback/key/value. It pairs a raw
    // mime/audio/mp4 as one value, just like mime/audio%2Fmp4.
    final path = uri.path.replaceAllMapped(
        _rawMimePair, (match) => '/mime/${match[1]}%2F${match[2]}');
    final fields = path.split('/').map(Uri.decodeComponent).toList();
    final start = fields.indexOf('videoplayback') + 1;
    if (start == 0 || start >= fields.length) return query;
    final parameters =
        query.map((key, values) => MapEntry(key, values.toList()));
    for (int index = start; index < fields.length; index += 2) {
      final key = fields[index];
      parameters
          .putIfAbsent(key, () => [])
          .add(index + 1 < fields.length ? fields[index + 1] : '');
    }
    return parameters;
  } on FormatException {
    return null;
  }
}

String? _positiveInteger(String? value) {
  if (value == null || !RegExp(r'^[0-9]{1,19}$').hasMatch(value)) return null;
  final number = int.tryParse(value);
  return number != null && number > 0 ? number.toString() : null;
}

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

bool _isManifestUrl(String value) {
  final path = Uri.parse(value).path.toLowerCase();
  return path.contains('/api/manifest/') ||
      path.endsWith('.mpd') ||
      path.endsWith('.m3u') ||
      path.endsWith('.m3u8');
}
