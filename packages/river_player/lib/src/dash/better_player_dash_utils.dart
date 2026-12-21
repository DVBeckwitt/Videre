import 'package:river_player/src/asms/better_player_asms_audio_track.dart';
import 'package:river_player/src/asms/better_player_asms_data_holder.dart';
import 'package:river_player/src/asms/better_player_asms_subtitle.dart';
import 'package:river_player/src/asms/better_player_asms_track.dart';
import 'package:river_player/src/core/better_player_utils.dart';
import 'package:river_player/src/hls/hls_parser/mime_types.dart';
import 'package:xml/xml.dart';

///DASH helper class
class BetterPlayerDashUtils {
  static Future<BetterPlayerAsmsDataHolder> parse(
      String data, String masterPlaylistUrl) async {
    List<BetterPlayerAsmsTrack> tracks = [];
    final List<BetterPlayerAsmsAudioTrack> audios = [];
    final List<BetterPlayerAsmsSubtitle> subtitles = [];
    try {
      int audiosCount = 0;
      final document = XmlDocument.parse(data);
      final adaptationSets = document.findAllElements('AdaptationSet');
      adaptationSets.forEach((node) {
        final mimeType = _mimeType(node);
        final contentType = node.getAttribute('contentType');

        if ((mimeType != null && MimeTypes.isVideo(mimeType)) ||
            contentType == 'video') {
          tracks = tracks + parseVideo(node);
        } else if ((mimeType != null && MimeTypes.isAudio(mimeType)) ||
            contentType == 'audio') {
          audios.add(parseAudio(node, audiosCount));
          audiosCount += 1;
        } else if (MimeTypes.isText(node.getAttribute('mimeType'))) {
          subtitles.add(parseSubtitle(masterPlaylistUrl, node));
        }
      });
    } catch (exception) {
      BetterPlayerUtils.log(
          "Exception on DASH parse: ${exception.runtimeType}");
    }
    return BetterPlayerAsmsDataHolder(
        tracks: tracks, audios: audios, subtitles: subtitles);
  }

  static String? _mimeType(XmlElement node) =>
      node.getAttribute('mimeType') ??
      node.getElement('Representation')?.getAttribute('mimeType');

  static int _frameRate(String? value) {
    final parts = value?.trim().split('/') ?? [];
    if (parts.isEmpty || parts.length > 2) return 0;
    final numerator = int.tryParse(parts.first);
    final denominator = parts.length == 2 ? int.tryParse(parts.last) : 1;
    if (numerator == null ||
        denominator == null ||
        numerator <= 0 ||
        denominator <= 0) {
      return 0;
    }
    // The track model stores integer FPS, while DASH also permits ratios.
    return (numerator / denominator).round();
  }

  static List<BetterPlayerAsmsTrack> parseVideo(XmlElement node) {
    final List<BetterPlayerAsmsTrack> tracks = [];

    final representations = node.findAllElements('Representation');

    representations.forEach((representation) {
      String? attribute(String name) =>
          representation.getAttribute(name) ?? node.getAttribute(name);
      final String? id = representation.getAttribute('id');
      final int width = int.tryParse(attribute('width') ?? '') ?? 0;
      final int height = int.tryParse(attribute('height') ?? '') ?? 0;
      final int bitrate = int.tryParse(attribute('bandwidth') ?? '') ?? 0;
      final int frameRate = _frameRate(attribute('frameRate'));
      final String? codecs = attribute('codecs');
      final String? mimeType =
          MimeTypes.getMediaMimeType(codecs ?? '') ?? attribute('mimeType');
      tracks.add(BetterPlayerAsmsTrack(
          id, width, height, bitrate, frameRate, codecs, mimeType));
    });

    return tracks;
  }

  static BetterPlayerAsmsAudioTrack parseAudio(XmlElement node, int index) {
    final String segmentAlignmentStr =
        node.getAttribute('segmentAlignment') ?? '';
    final representation = node.getElement('Representation');
    final nestedLabel = node.getElement('Label')?.innerText.trim() ??
        representation?.getElement('Label')?.innerText.trim();
    String? label = node.getAttribute('label') ??
        (nestedLabel?.isNotEmpty == true ? nestedLabel : null) ??
        representation?.getAttribute('label');
    final roles = node
        .findAllElements('Role')
        .map((role) => role.getAttribute('value')?.trim().toLowerCase())
        .whereType<String>()
        .toSet()
        .toList(growable: false);
    final isDefault = ['true', '1']
            .contains((node.getAttribute('default') ?? '').toLowerCase()) ||
        roles.contains('default');
    final String? language =
        node.getAttribute('lang') ?? representation?.getAttribute('lang');
    final String? mimeType = _mimeType(node);

    label ??= language;

    return BetterPlayerAsmsAudioTrack(
        id: index,
        adaptationSetId: node.getAttribute('id'),
        isDash: true,
        roles: roles,
        isDefault: isDefault,
        segmentAlignment: segmentAlignmentStr.toLowerCase() == 'true',
        label: label,
        language: language,
        mimeType: mimeType);
  }

  static BetterPlayerAsmsSubtitle parseSubtitle(
      String masterPlaylistUrl, XmlElement node) {
    final String segmentAlignmentStr =
        node.getAttribute('segmentAlignment') ?? '';
    String? name = node.getAttribute('label');
    final String? language = node.getAttribute('lang');
    final String? mimeType = node.getAttribute('mimeType');
    String? url =
        node.getElement('Representation')?.getElement('BaseURL')?.value;
    if (url?.contains("http") == false) {
      final Uri masterPlaylistUri = Uri.parse(masterPlaylistUrl);
      final pathSegments = <String>[...masterPlaylistUri.pathSegments];
      pathSegments[pathSegments.length - 1] = url!;
      url = Uri(
              scheme: masterPlaylistUri.scheme,
              host: masterPlaylistUri.host,
              port: masterPlaylistUri.port,
              pathSegments: pathSegments)
          .toString();
    }

    if (url != null && url.startsWith('//')) {
      url = 'https:$url';
    }

    name ??= language;

    return BetterPlayerAsmsSubtitle(
        name: name,
        language: language,
        mimeType: mimeType,
        segmentAlignment: segmentAlignmentStr.toLowerCase() == 'true',
        url: url,
        realUrls: [url ?? '']);
  }
}
