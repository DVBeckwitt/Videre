import 'dart:convert';
import 'dart:io';

import 'package:river_player/src/configuration/better_player_video_format.dart';
import 'package:river_player/src/core/better_player_utils.dart';
import 'package:river_player/src/dash/better_player_dash_utils.dart';
import 'package:river_player/src/hls/better_player_hls_utils.dart';

import 'better_player_asms_data_holder.dart';

///Base helper class for ASMS parsing.
class BetterPlayerAsmsUtils {
  static final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5);

  static BetterPlayerVideoFormat? _inferFormat(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase();
    if (path == null) return null;
    if (path.endsWith('.m3u8')) return BetterPlayerVideoFormat.hls;
    if (path.endsWith('.mpd') || path.endsWith('.dash')) {
      return BetterPlayerVideoFormat.dash;
    }
    final segments = path.split('/');
    if (segments.contains('dash')) return BetterPlayerVideoFormat.dash;
    if (segments.contains('m3u8')) return BetterPlayerVideoFormat.hls;
    return null;
  }

  static bool isDataSourceAsms(String url) => _inferFormat(url) != null;

  static bool isDataSourceHls(String url) =>
      _inferFormat(url) == BetterPlayerVideoFormat.hls;

  static bool isDataSourceDash(String url) =>
      _inferFormat(url) == BetterPlayerVideoFormat.dash;

  ///Parse playlist based on type of stream.
  static Future<BetterPlayerAsmsDataHolder> parse(
      String data, String masterPlaylistUrl,
      {BetterPlayerVideoFormat? format, bool loadSubtitles = true}) {
    return (format ?? _inferFormat(masterPlaylistUrl)) ==
            BetterPlayerVideoFormat.dash
        ? BetterPlayerDashUtils.parse(data, masterPlaylistUrl)
        : BetterPlayerHlsUtils.parse(data, masterPlaylistUrl,
            loadSubtitles: loadSubtitles);
  }

  /// Parse a known DASH document even when its admitted URL is opaque.
  static Future<BetterPlayerAsmsDataHolder> parseDash(
          String data, String manifestUrl) =>
      BetterPlayerDashUtils.parse(data, manifestUrl);

  ///Request data from given uri along with headers. May return null if resource
  ///is not available or on error.
  static Future<String?> getDataFromUrl(
    String url, [
    Map<String, String?>? headers,
  ]) async {
    try {
      final request = await _httpClient.getUrl(Uri.parse(url));
      headers?.forEach((name, value) => request.headers.add(name, value!));
      final response = await request.close();
      return await response.transform(const Utf8Decoder()).join();
    } catch (exception) {
      BetterPlayerUtils.log("GetDataFromUrl failed: ${exception.runtimeType}");
      return null;
    }
  }
}
