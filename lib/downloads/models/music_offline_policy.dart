import '../../utils/interfaces/db.dart';
import '../../videos/models/sponsor_segment_types.dart';

enum MusicOfflineQuality {
  highest(null),
  balanced(128000),
  dataSaver(64000);

  /// Target for both the source rendition and the encoded offline file.
  final int? targetBitrate;

  const MusicOfflineQuality(this.targetBitrate);
}

/// Identifies the initiating profile, account and origin, and preserves the
/// user's queue order while transfers wait for Wi-Fi or an app restart.
typedef MusicQueueDownload = ({String sourceOwner, int order});

/// A Music download keeps these choices for every attempt. Wi-Fi-only adds a
/// restriction to the profile's download settings.
class MusicOfflinePolicy {
  final MusicOfflineQuality quality;
  final bool wifiOnly;
  final bool removeSponsorSegments;

  final MusicQueueDownload? queueRequest;

  /// The saved queue account of a new request. A legacy request used the job's
  /// transfer account for both owners.
  final String? queueAccountId;

  const MusicOfflinePolicy({
    this.quality = MusicOfflineQuality.highest,
    this.wifiOnly = false,
    this.removeSponsorSegments = true,
    this.queueRequest,
    this.queueAccountId,
  });

  factory MusicOfflinePolicy.fromJson(Object? json) {
    if (json is! Map) {
      return const MusicOfflinePolicy(removeSponsorSegments: false);
    }
    final queue = json['queueRequest'];
    return MusicOfflinePolicy(
      quality: MusicOfflineQuality.values.asNameMap()[json['quality']] ??
          MusicOfflineQuality.highest,
      wifiOnly: json['wifiOnly'] == true,
      // Queued jobs and playlist pins created before this choice saved full audio.
      removeSponsorSegments: json['removeSponsorSegments'] == true,
      queueRequest: switch (queue) {
        null => null,
        {'sourceOwner': final String owner, 'order': final int order} => (
            sourceOwner: owner,
            order: order
          ),
        // A malformed source binding cannot match an instance.
        _ => (sourceOwner: '', order: 0),
      },
      queueAccountId: queue is Map && queue.containsKey('queueAccountId')
          ? switch (queue['queueAccountId']) {
              final String id => id,
              _ => '',
            }
          : null,
    );
  }

  Map<String, Object> toJson() => {
        'quality': quality.name,
        'wifiOnly': wifiOnly,
        'removeSponsorSegments': removeSponsorSegments,
        if (queueRequest case final request?)
          'queueRequest': {
            'sourceOwner': request.sourceOwner,
            'order': request.order,
            if (queueAccountId case final id?) 'queueAccountId': id,
          },
      };

  MusicOfflinePolicy copyWith({
    MusicOfflineQuality? quality,
    bool? wifiOnly,
    bool? removeSponsorSegments,
    MusicQueueDownload? queueRequest,
    String? queueAccountId,
  }) =>
      MusicOfflinePolicy(
        quality: quality ?? this.quality,
        wifiOnly: wifiOnly ?? this.wifiOnly,
        removeSponsorSegments:
            removeSponsorSegments ?? this.removeSponsorSegments,
        queueRequest: queueRequest ?? this.queueRequest,
        queueAccountId: queueAccountId ?? this.queueAccountId,
      );

  MusicOfflinePolicy withSponsorBlockAvailability(IDbClient owner) =>
      !removeSponsorSegments || SponsorSegmentType.serviceEnabled(owner)
          ? this
          : copyWith(removeSponsorSegments: false);

  @override
  bool operator ==(Object other) =>
      other is MusicOfflinePolicy &&
      other.quality == quality &&
      other.wifiOnly == wifiOnly &&
      other.removeSponsorSegments == removeSponsorSegments &&
      other.queueRequest == queueRequest &&
      other.queueAccountId == queueAccountId;

  @override
  int get hashCode => Object.hash(
      quality, wifiOnly, removeSponsorSegments, queueRequest, queueAccountId);
}
