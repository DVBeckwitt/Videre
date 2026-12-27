import 'package:river_player/src/hls/hls_parser/exception.dart';
import 'package:river_player/src/hls/hls_parser/mime_types.dart';

class LibUtil {
  static String? getCodecsOfType(String? codecs, int trackType) {
    final output = Util.splitCodecs(codecs)
        .where((codec) => trackType == MimeTypes.getTrackTypeOfCodec(codec))
        .join(',');
    return output.isEmpty ? null : output;
  }

  static final _programTime = RegExp(
      r'^(\d{4}-\d\d-\d\d[Tt]\d\d:\d\d:\d\d(?:[.,]\d+)?)(?:[Zz]|([+-])(\d\d?):?(\d\d))?$');

  static int parseXsDateTimeUs(String value) {
    final time = _programTime.firstMatch(value);
    if (time == null) throw ParserException('Invalid program date/time');
    final zone = time[2] == null
        ? 'Z'
        : '${time[2]}${time[3]!.padLeft(2, '0')}:${time[4]}';
    return DateTime.parse('${time[1]!.toUpperCase()}$zone')
        .microsecondsSinceEpoch;
  }
}

class Util {
  static const int selectionFlagDefault = 1;
  static const int selectionFlagForced = 1 << 1; // 2
  static const int selectionFlagAutoSelect = 1 << 2; // 4
  static const int roleFlagDescribesVideo = 1 << 9;
  static const int roleFlagDescribesMusicAndSound = 1 << 10;
  static const int roleFlagTranscribesDialog = 1 << 12;
  static const int roleFlagEasyToRead = 1 << 13;

  /// A type constant for tracks of unknown type.
  static const int trackTypeUnknown = -1;

  /// A type constant for audio tracks.
  static const int trackTypeAudio = 1;

  /// A type constant for video tracks.
  static const int trackTypeVideo = 2;

  /// A type constant for text tracks.
  static const int trackTypeText = 3;

  /// A type constant for metadata tracks.
  static const int trackTypeMetadata = 4;

  /// A type constant for camera motion tracks.
  static const int trackTypeCameraMotion = 5;

  static List<String> splitCodecs(String? codecs) => codecs?.isNotEmpty != true
      ? <String>[]
      : codecs!.trim().split(RegExp('(\\s*,\\s*)'));
}

class CencType {
  static const String cenc = 'TYPE_CENC';
  static const String cnbs = 'TYPE_CBCS';
}
