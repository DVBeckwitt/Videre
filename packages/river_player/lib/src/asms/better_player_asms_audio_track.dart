///Representation of HLS / DASH audio track
class BetterPlayerAsmsAudioTrack {
  ///Audio index in DASH xml or Id of track inside HLS playlist
  final int? id;

  ///segmentAlignment
  final bool? segmentAlignment;

  ///Description of the audio
  final String? label;

  ///Language code
  final String? language;

  ///Url of audio track
  final String? url;

  ///mimeType of the audio track
  final String? mimeType;

  /// DASH adaptation-set identity (when present in the manifest).
  final String? adaptationSetId;

  final bool isDash;
  final List<String> roles;
  final bool isDefault;

  String get _description => [label ?? '', ...roles].join(' ').toLowerCase();

  bool get isAutoDubbed =>
      RegExp(r'auto[ -]?dub(?:bed)?').hasMatch(_description);
  bool get isDubbed =>
      isAutoDubbed || RegExp(r'\bdub(?:bed)?\b').hasMatch(_description);
  bool get isOriginal =>
      !isDubbed && RegExp(r'\boriginal\b').hasMatch(_description);
  bool get isMain => roles.any((role) => role.toLowerCase() == 'main');
  String? get variant =>
      _description.contains('stable volume') ? 'Stable Volume' : null;

  BetterPlayerAsmsAudioTrack(
      {this.id,
      this.segmentAlignment,
      this.label,
      this.language,
      this.url,
      this.mimeType,
      this.adaptationSetId,
      this.isDash = false,
      this.roles = const [],
      this.isDefault = false});
}
