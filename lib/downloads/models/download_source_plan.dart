import 'package:flutter/foundation.dart';

import '../../music/services/cached_music.dart';
import '../../network/activity_instance_route.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';

/// Exact saved account guarded against an address change under the same ID.
/// Credentials and media URLs are resolved again at use time.
typedef DownloadAccountRef = ({String accountId, String ownerKey});

@immutable
class DownloadSourcePlan {
  const DownloadSourcePlan._(this.profileId, this.accounts, this.startIndex);

  final String profileId;
  final List<DownloadAccountRef> accounts;
  final int startIndex;

  static Future<DownloadSourcePlan> resolve(IDbClient owner,
      {required bool publicContent, Server? originatingAccount}) async {
    final route = await ActivityInstanceRoute.resolve(
        owner, InstanceActivity.downloads,
        publicContent: publicContent, originatingAccount: originatingAccount);
    if (!publicContent &&
        originatingAccount != null &&
        cachedMusicOwner(originatingAccount) !=
            cachedMusicOwner(route.primary)) {
      throw StateError('The recording account has changed.');
    }
    final accounts = [
      for (final server in [route.primary, ...route.backups])
        if (cachedMusicOwner(server) case final key?)
          (accountId: server.accountId, ownerKey: key),
    ];
    if (accounts.isEmpty ||
        accounts.first.accountId != route.primary.accountId) {
      throw StateError('The download instance is unavailable.');
    }
    return DownloadSourcePlan._(
        route.owner.profileId, List.unmodifiable(accounts), 0);
  }

  static Future<DownloadSourcePlan> forVideo(IDbClient owner, Video? video,
      {bool publicContent = false, Server? originatingAccount}) {
    final bound = video?.watchSource;
    final saved = bound?.resolve(owner);
    if (bound != null && saved == null) {
      throw StateError('The recording account is unavailable.');
    }
    return resolve(owner,
        publicContent: bound == null &&
            video?.hasRestrictedDownloadVisibility != true &&
            (publicContent || video?.canRoutePublicly == true),
        originatingAccount: saved ??
            originatingAccount ??
            (video?.playbackConnection ?? video?.backendPlayback)?.server);
  }

  /// A successful preview can start the transfer on the backup that supplied
  /// the picker. Previously failed candidates are never tried in reverse.
  DownloadSourcePlan startingAt(int index) =>
      DownloadSourcePlan._(profileId, accounts, index);

  DownloadSourcePlan stayingAt(int index) => DownloadSourcePlan._(
      profileId, List.unmodifiable(accounts.take(index + 1)), index);

  Server? accountAt(IDbClient owner, int index) {
    if (owner.profileId != profileId || index < 0 || index >= accounts.length) {
      return null;
    }
    final ref = accounts[index];
    final current = owner.getAccount(ref.accountId);
    return current?.profileId == profileId &&
            cachedMusicOwner(current!) == ref.ownerKey
        ? current
        : null;
  }

  static DownloadSourcePlan? tryFromJson(Object? json) {
    if (json == null) return null; // Legacy jobs retain their original rules.
    // Corrupt new plans stay unavailable instead of widening their scope.
    const invalid = DownloadSourcePlan._('', [], 0);
    if (json
        case {
          'profileId': final String profile,
          'accounts': final List entries,
          'startIndex': final int start,
        } when profile.isNotEmpty && start >= 0 && start < entries.length) {
      final refs = <DownloadAccountRef>[];
      final ids = <String>{};
      for (final entry in entries) {
        if (entry case [final String account, final String ownerKey]
            when account.isNotEmpty &&
                _ownerDigest.hasMatch(ownerKey) &&
                ids.add(account)) {
          refs.add((accountId: account, ownerKey: ownerKey));
        } else {
          return invalid;
        }
      }
      return DownloadSourcePlan._(profile, List.unmodifiable(refs), start);
    }
    return invalid;
  }

  static final _ownerDigest = RegExp(r'^[0-9a-f]{64}$');

  Map<String, Object?> toJson() => {
        'profileId': profileId,
        'accounts': [
          for (final ref in accounts) [ref.accountId, ref.ownerKey]
        ],
        'startIndex': startIndex,
      };

  @override
  bool operator ==(Object other) =>
      other is DownloadSourcePlan &&
      profileId == other.profileId &&
      startIndex == other.startIndex &&
      listEquals(accounts, other.accounts);

  @override
  int get hashCode =>
      Object.hash(profileId, startIndex, Object.hashAll(accounts));
}
