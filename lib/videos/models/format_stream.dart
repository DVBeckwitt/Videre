import 'package:json_annotation/json_annotation.dart';

import 'adaptive_format.dart';

part 'format_stream.g.dart';

@JsonSerializable(explicitToJson: true)
class FormatStream {
  String url;
  @JsonKey(fromJson: parseStreamItag)
  String itag;
  String type;
  // A missing display label does not prevent opening an identified stream.
  @JsonKey(defaultValue: '')
  String quality;
  String? container;
  String? encoding;
  String? qualityLabel;
  String? resolution;
  String? size;
  @JsonKey(fromJson: AudioTrack.fromJson)
  AudioTrack? audioTrack;

  FormatStream(this.url, this.itag, this.type, this.quality, this.container,
      this.encoding, this.qualityLabel, this.resolution, this.size,
      {this.audioTrack});

  /// The retired combined 720p stream can still appear in instance metadata.
  /// Adaptive 720p video is represented by AdaptiveFormat, not this format.
  @JsonKey(includeFromJson: false, includeToJson: false)
  bool get isLegacyHd720 =>
      itag.trim() == '22' || quality.trim().toLowerCase() == 'hd720';

  factory FormatStream.fromJson(Map<String, dynamic> json) =>
      _$FormatStreamFromJson(json);

  Map<String, dynamic> toJson() => _$FormatStreamToJson(this);
}
