enum MusicOfflineQuality {
  highest(null),
  balanced(128000),
  dataSaver(64000);

  /// Target for both the source rendition and the encoded offline file.
  final int? targetBitrate;

  const MusicOfflineQuality(this.targetBitrate);
}

/// A Music download keeps these choices for every attempt. Wi-Fi-only adds a
/// restriction to the profile's download settings.
class MusicOfflinePolicy {
  final MusicOfflineQuality quality;
  final bool wifiOnly;
  final bool removeSponsorSegments;

  const MusicOfflinePolicy({
    this.quality = MusicOfflineQuality.highest,
    this.wifiOnly = false,
    this.removeSponsorSegments = true,
  });

  factory MusicOfflinePolicy.fromJson(Object? json) {
    if (json is! Map) {
      return const MusicOfflinePolicy(removeSponsorSegments: false);
    }
    return MusicOfflinePolicy(
      quality: MusicOfflineQuality.values.asNameMap()[json['quality']] ??
          MusicOfflineQuality.highest,
      wifiOnly: json['wifiOnly'] == true,
      // Queued jobs and playlist pins created before this choice saved full audio.
      removeSponsorSegments: json['removeSponsorSegments'] == true,
    );
  }

  Map<String, Object> toJson() => {
        'quality': quality.name,
        'wifiOnly': wifiOnly,
        'removeSponsorSegments': removeSponsorSegments,
      };

  MusicOfflinePolicy copyWith({
    MusicOfflineQuality? quality,
    bool? wifiOnly,
    bool? removeSponsorSegments,
  }) =>
      MusicOfflinePolicy(
        quality: quality ?? this.quality,
        wifiOnly: wifiOnly ?? this.wifiOnly,
        removeSponsorSegments:
            removeSponsorSegments ?? this.removeSponsorSegments,
      );

  @override
  bool operator ==(Object other) =>
      other is MusicOfflinePolicy &&
      other.quality == quality &&
      other.wifiOnly == wifiOnly &&
      other.removeSponsorSegments == removeSponsorSegments;

  @override
  int get hashCode => Object.hash(quality, wifiOnly, removeSponsorSegments);
}
