import 'package:json_annotation/json_annotation.dart';

part 'caption.g.dart';

Object? _captionLanguage(Map json, String key) =>
    json[key] ?? json['language_code'];

@JsonSerializable()
class Caption {
  String label;
  @JsonKey(readValue: _captionLanguage)
  String? languageCode;
  String url;

  Caption(this.label, this.languageCode, this.url);

  static int preferredIndex(List<Caption> captions,
      {required String lastLabel, required String languageCode}) {
    final last = captions.indexWhere((caption) => caption.label == lastLabel);
    if (last >= 0) return last;
    final locale =
        captions.indexWhere((caption) => caption.languageCode == languageCode);
    return locale >= 0 ? locale : 0;
  }

  factory Caption.fromJson(Map<String, dynamic> json) =>
      _$CaptionFromJson(json);

  Map<String, dynamic> toJson() => _$CaptionToJson(this);
}
