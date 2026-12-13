import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../network/gateway_context.dart';
import '../../network/youtube_privacy.dart';
import '../../settings/models/db/server.dart';
import '../../videos/models/music_metadata.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../../player/media_source.dart';
import '../../player/models/music_audio_quality.dart';

final _digest = RegExp(r'^[0-9a-f]{64}$');
final _contentId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

Map<String, Object?>? musicCacheOwnerDescriptor(Server server) {
  final url = parseMediaUrl(server.url);
  if (url == null ||
      server.profileId.isEmpty ||
      server.accountId.isEmpty ||
      server.profileId.length > 4096 ||
      server.accountId.length > 4096) {
    return null;
  }
  final uri = Uri.parse(url);
  if (isOfficialYoutubeUrl(uri)) return null;
  final gateway = GatewayRequestContext.forAccount(
      server.profileId, server.accountId, server.url);
  return {
    'profileId': server.profileId,
    'accountId': server.accountId,
    'origin': uri.origin,
    if (gateway != null) 'gatewayContext': gateway.encoded,
  };
}

String? cachedMusicOwner(Server server) {
  final owner = musicCacheOwnerDescriptor(server);
  if (owner == null) return null;
  return sha256
      .convert(utf8.encode(jsonEncode([
        owner['profileId'],
        owner['accountId'],
        owner['origin'],
      ])))
      .toString();
}

class CachedMusicSong {
  final String videoId;
  final String title;
  final String artist;
  final int lengthSeconds;
  final String rendition;

  const CachedMusicSong({
    required this.videoId,
    required this.title,
    required this.artist,
    required this.lengthSeconds,
    required this.rendition,
  });

  static CachedMusicSong? _parse(Object? value) {
    if (value
        case {
          'videoId': final String id,
          'title': final String title,
          'artist': final String artist,
          'lengthSeconds': final int seconds,
          'rendition': final String rendition,
        }
        when _contentId.stringMatch(id) == id &&
            title.trim().isNotEmpty &&
            seconds > 0 &&
            _digest.stringMatch(rendition) == rendition) {
      return CachedMusicSong(
          videoId: id,
          title: title,
          artist: artist,
          lengthSeconds: seconds,
          rendition: rendition);
    }
    return null;
  }

  Video playbackEntry(String owner, {Server? server}) => Video(
        videoId: videoId,
        title: title,
        author: artist,
        lengthSeconds: lengthSeconds,
        musicMetadata: MusicMetadata(title: title, artist: artist),
        playbackSourceId: CachedMusicPlayback(owner, rendition),
        watchSource:
            server == null ? null : WatchVideoAccount.fromServer(server),
      );
}

Future<List<CachedMusicSong>> listCachedMusicSongs(Server server,
    {bool currentRangesOnly = false}) async {
  final owner = musicCacheOwnerDescriptor(server);
  if (owner == null) return const [];
  final values = await PlaybackCache.cachedMusicSongs({
    ...owner,
    if (currentRangesOnly) 'currentRangesOnly': true,
  });
  final songs = <String, CachedMusicSong>{};
  for (final value in values) {
    final song = CachedMusicSong._parse(value);
    if (song != null) songs.putIfAbsent(song.videoId, () => song);
  }
  return songs.values.toList();
}

/// Only a public recording's preferred audio format can stand in for a
/// catalog tap. Explicit offline selections use their own exact pins instead.
String cachedMusicPreference(Server server, MusicStreamingQuality quality) =>
    sha256
        .convert(utf8.encode(jsonEncode([
          server.url,
          server.backendSelector?.selectedValue(server),
          quality.name,
        ])))
        .toString();

/// Unlike an offline pin, this optimization is never serialized. An eviction
/// between lookup and decoder open permits normal same-recording recovery.
class ReusedMusicAudio {
  final CachedMusicPlayback selection;
  final String preference;

  const ReusedMusicAudio(this.selection, this.preference);
}

Future<Video?> reuseCachedMusicAudio(
    Video entry, Server server, MusicStreamingQuality quality) async {
  final owner = musicCacheOwnerDescriptor(server);
  if (owner == null ||
      !PlaybackCache.supported ||
      !entry.canRoutePublicly ||
      entry.isUpcoming == true ||
      entry.liveNow == true ||
      entry.musicMetadata == null ||
      entry.explicitMusicDownload != null ||
      entry.downloadPlaybackOnly ||
      entry.playbackSourceId != null ||
      entry.hasOnlinePlaybackDetails ||
      _contentId.stringMatch(entry.videoId) != entry.videoId) {
    return null;
  }
  final preference = cachedMusicPreference(server, quality);
  try {
    final value = await PlaybackCache.cachedMusicForPlayback({
      ...owner,
      'contentId': entry.videoId,
      'preference': preference,
    }).timeout(const Duration(milliseconds: 500));
    final song = CachedMusicSong._parse(value);
    if (song == null ||
        song.videoId != entry.videoId ||
        (entry.lengthSeconds != null &&
            entry.lengthSeconds != song.lengthSeconds)) {
      return null;
    }
    final selection = CachedMusicPlayback(
        cachedMusicOwner(server)!, song.rendition,
        account: WatchVideoAccount.fromServer(server), currentRangesOnly: true);
    return entry.copyWith(
        lengthSeconds: song.lengthSeconds,
        playbackSourceId: ReusedMusicAudio(selection, preference));
  } on Exception {
    // An optional or busy disk cache must not block normal source admission.
    return null;
  }
}

Future<CachedMusicRemoval> removeCachedMusicSong(
    Server server, CachedMusicSong song) async {
  final owner = musicCacheOwnerDescriptor(server);
  if (owner == null) return CachedMusicRemoval.missing;
  return PlaybackCache.removeCachedMusicSong({
    ...owner,
    'contentId': song.videoId,
    'rendition': song.rendition,
  });
}

/// A cache-only occurrence retains its owner and rendition when copied or
/// restored. The native cache separately checks the current disk bytes.
class CachedMusicPlayback {
  final String owner;
  final String rendition;
  final WatchVideoAccount? account;
  final bool currentRangesOnly;

  const CachedMusicPlayback(this.owner, this.rendition,
      {this.account, this.currentRangesOnly = false});

  static CachedMusicPlayback? of(Video? video) =>
      switch (video?.playbackSourceId) {
        final CachedMusicPlayback cached => cached,
        _ => null,
      };

  static CachedMusicPlayback? tryParse(Object? value) {
    if (value is! Map) return null;
    final account = WatchVideoAccount.tryParse(value['account']);
    if (value.containsKey('account') && account == null) return null;
    final currentRangesOnly = value['currentRangesOnly'] ?? false;
    if (currentRangesOnly is! bool) return null;
    if (value
        case {
          'owner': final String owner,
          'rendition': final String rendition,
        }
        when _digest.stringMatch(owner) == owner &&
            _digest.stringMatch(rendition) == rendition) {
      return CachedMusicPlayback(owner, rendition,
          account: account, currentRangesOnly: currentRangesOnly);
    }
    return null;
  }

  Map<String, Object> toJson() => {
        'owner': owner,
        'rendition': rendition,
        if (account case final binding?) 'account': binding.toJson(),
        if (currentRangesOnly) 'currentRangesOnly': true,
      };

  Uri get uri =>
      Uri(scheme: 'videre-cache', host: 'music', path: '/$rendition');

  Map<String, Object?>? source(Server server, String videoId,
      {String? preference}) {
    if (!PlaybackCache.supported ||
        (account != null && account != WatchVideoAccount.fromServer(server)) ||
        cachedMusicOwner(server) != owner ||
        _contentId.stringMatch(videoId) != videoId ||
        _digest.stringMatch(rendition) != rendition) {
      return null;
    }
    return {
      'cachedMusic': {
        ...musicCacheOwnerDescriptor(server)!,
        'contentId': videoId,
        'rendition': rendition,
        if (currentRangesOnly) 'currentRangesOnly': true,
        if (preference != null) 'preference': preference,
      },
    };
  }
}
