import 'package:river_player/src/asms/better_player_asms_audio_track.dart';
import 'package:river_player/src/asms/better_player_asms_data_holder.dart';
import 'package:river_player/src/asms/better_player_asms_subtitle.dart';
import 'package:river_player/src/asms/better_player_asms_subtitle_segment.dart';
import 'package:river_player/src/asms/better_player_asms_track.dart';
import 'package:river_player/src/asms/better_player_asms_utils.dart';
import 'package:river_player/src/core/better_player_utils.dart';
import 'package:river_player/src/hls/hls_parser/hls_master_playlist.dart';
import 'package:river_player/src/hls/hls_parser/hls_media_playlist.dart';
import 'package:river_player/src/hls/hls_parser/hls_playlist_parser.dart';
import 'package:river_player/src/hls/hls_parser/rendition.dart';
import 'package:river_player/src/hls/hls_parser/segment.dart';
import 'package:river_player/src/hls/hls_parser/util.dart';

///HLS helper class
class BetterPlayerHlsUtils {
  static Future<BetterPlayerAsmsDataHolder> parse(
      String data, String masterPlaylistUrl,
      {bool loadSubtitles = true}) async {
    final master = await _tryMaster(data, masterPlaylistUrl);
    return BetterPlayerAsmsDataHolder(
      tracks: _tracks(master),
      subtitles: loadSubtitles ? await _subtitles(master) : [],
      audios: _audios(master),
    );
  }

  static Future<HlsMasterPlaylist?> _readMaster(String data, String url) async {
    final playlist =
        await HlsPlaylistParser.create().parseString(Uri.parse(url), data);
    return playlist is HlsMasterPlaylist ? playlist : null;
  }

  static Future<HlsMasterPlaylist?> _tryMaster(String data, String url) async {
    try {
      return await _readMaster(data, url);
    } catch (error) {
      BetterPlayerUtils.log('Exception on HLS parse: ${error.runtimeType}');
      return null;
    }
  }

  static Future<List<BetterPlayerAsmsTrack>> parseTracks(
          String data, String masterPlaylistUrl) async =>
      _tracks(await _tryMaster(data, masterPlaylistUrl));

  static List<BetterPlayerAsmsTrack> _tracks(HlsMasterPlaylist? master) => [
        if (master != null && master.variants.isNotEmpty)
          BetterPlayerAsmsTrack.defaultTrack(),
        if (master != null)
          for (final variant in master.variants)
            BetterPlayerAsmsTrack('', variant.format.width,
                variant.format.height, variant.format.bitrate, 0, '', ''),
      ];

  static Future<List<BetterPlayerAsmsSubtitle>> parseSubtitles(
          String data, String masterPlaylistUrl) async =>
      _subtitles(await _tryMaster(data, masterPlaylistUrl));

  static Future<List<BetterPlayerAsmsSubtitle>> _subtitles(
      HlsMasterPlaylist? master) async {
    final subtitles = <BetterPlayerAsmsSubtitle>[];
    if (master != null) {
      for (final rendition in master.subtitles) {
        final subtitle = await _parseSubtitlesPlaylist(rendition);
        if (subtitle != null) subtitles.add(subtitle);
      }
    }
    return subtitles;
  }

  static bool _isDefault(Rendition rendition) =>
      ((rendition.format.selectionFlags ?? 0) & Util.selectionFlagDefault) != 0;

  ///Parse HLS subtitles playlist. If subtitles are segmented (more than 1
  ///segment is present in playlist), then setup subtitles as segmented.
  ///Segmented subtitles are loading with JIT policy, when video is playing
  ///to prevent massive load od video start. Segmented subtitles will have
  ///filled segments list which contains start, end and url of subtitles based
  ///on time in playlist.
  static Future<BetterPlayerAsmsSubtitle?> _parseSubtitlesPlaylist(
      Rendition rendition) async {
    try {
      final HlsPlaylistParser _hlsPlaylistParser = HlsPlaylistParser.create();
      final playlistUrl = rendition.url;
      if (playlistUrl == null) return null;
      final subtitleData =
          await BetterPlayerAsmsUtils.getDataFromUrl(playlistUrl.toString());
      if (subtitleData == null) {
        return null;
      }

      final parsedSubtitle =
          await _hlsPlaylistParser.parseString(playlistUrl, subtitleData);
      final hlsMediaPlaylist = parsedSubtitle as HlsMediaPlaylist;
      final hlsSubtitlesUrls = <String>[];

      final List<BetterPlayerAsmsSubtitleSegment> asmsSegments = [];
      final bool isSegmented = hlsMediaPlaylist.segments.length > 1;
      for (final Segment segment in hlsMediaPlaylist.segments) {
        final realUrl = playlistUrl.resolve(segment.url!).toString();
        hlsSubtitlesUrls.add(realUrl);

        if (isSegmented) {
          final start = segment.relativeStartTimeUs ?? 0;
          asmsSegments.add(
            BetterPlayerAsmsSubtitleSegment(
              Duration(microseconds: start),
              Duration(microseconds: start + segment.durationUs!),
              realUrl,
            ),
          );
        }
      }

      return BetterPlayerAsmsSubtitle(
          name: rendition.format.label,
          language: rendition.format.language,
          url: playlistUrl.toString(),
          realUrls: hlsSubtitlesUrls,
          isSegmented: isSegmented,
          segmentsTime: hlsMediaPlaylist.targetDurationUs == null
              ? null
              : hlsMediaPlaylist.targetDurationUs! ~/ 1000,
          segments: asmsSegments,
          isDefault: _isDefault(rendition));
    } catch (exception) {
      BetterPlayerUtils.log(
          "Failed to process subtitles playlist: ${exception.runtimeType}");
      return null;
    }
  }

  static Future<List<BetterPlayerAsmsAudioTrack>> parseLanguages(
      String data, String masterPlaylistUrl) async {
    return _audios(await _readMaster(data, masterPlaylistUrl));
  }

  static List<BetterPlayerAsmsAudioTrack> _audios(HlsMasterPlaylist? master) {
    final audios = <BetterPlayerAsmsAudioTrack>[];
    if (master != null) {
      for (final audio in master.audios) {
        audios.add(BetterPlayerAsmsAudioTrack(
          id: audios.length,
          label: audio.name,
          language: audio.format.language,
          url: audio.url.toString(),
          isDefault: _isDefault(audio),
        ));
      }
    }
    return audios;
  }
}
