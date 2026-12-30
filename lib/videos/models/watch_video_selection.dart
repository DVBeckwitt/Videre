import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import 'video.dart';

/// The saved account and endpoint that own a source-bound recording.
class WatchVideoAccount {
  final String profileId;
  final String accountId;
  final String _endpointHash;
  final bool isProvisionalPlaylistOrigin;

  const WatchVideoAccount._(this.profileId, this.accountId, this._endpointHash,
      {this.isProvisionalPlaylistOrigin = false});

  factory WatchVideoAccount.fromServer(Server account) => WatchVideoAccount._(
      account.profileId, account.accountId, _hashEndpoint(account));

  static String _hashEndpoint(Server account) =>
      sha256.convert(utf8.encode(account.url)).toString();

  WatchVideoAccount asBound() => isProvisionalPlaylistOrigin
      ? WatchVideoAccount._(profileId, accountId, _endpointHash)
      : this;

  Server? resolve(IDbClient owner) {
    if (owner.profileId != profileId) return null;
    final account = owner.getAccount(accountId);
    return account != null && _hashEndpoint(account) == _endpointHash
        ? account
        : null;
  }

  List<String> toJson() => [
        profileId,
        accountId,
        _endpointHash,
        if (isProvisionalPlaylistOrigin) 'playlist',
      ];

  static WatchVideoAccount? tryParse(Object? value) {
    if (value
        case [
          String profileId,
          String accountId,
          String endpointHash,
          ...final scope
        ]
        when (scope.isEmpty ||
                scope.length == 1 && scope.single == 'playlist') &&
            profileId.isNotEmpty &&
            profileId.length <= 512 &&
            accountId.isNotEmpty &&
            accountId.length <= 4096 &&
            RegExp(r'^[a-f0-9]{64}$').stringMatch(endpointHash) ==
                endpointHash) {
      return WatchVideoAccount._(profileId, accountId, endpointHash,
          isProvisionalPlaylistOrigin: scope.isNotEmpty);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is WatchVideoAccount &&
      other.profileId == profileId &&
      other.accountId == accountId &&
      other._endpointHash == _endpointHash &&
      other.isProvisionalPlaylistOrigin == isProvisionalPlaylistOrigin;

  @override
  int get hashCode => Object.hash(
      profileId, accountId, _endpointHash, isProvisionalPlaylistOrigin);
}

/// Provenance carried from a Watch card or playlist into its details route.
class WatchVideoSelection {
  final bool publicContent;
  final WatchVideoAccount? source;
  final bool isShort;
  final String? _serverHistoryId;

  const WatchVideoSelection._(this.publicContent, this.source,
      {this.isShort = false, String? serverHistoryId})
      : _serverHistoryId = serverHistoryId;

  const WatchVideoSelection.fromShortLink()
      : this._(false, null, isShort: true);

  factory WatchVideoSelection.fromVideo(Video video,
      {Server? originatingAccount, bool fromServerHistory = false}) {
    if (video.canRoutePublicly) {
      return WatchVideoSelection._(true, null, isShort: video.isShort);
    }
    final account =
        (video.playbackConnection ?? video.backendPlayback)?.server ??
            originatingAccount;
    return WatchVideoSelection._(
        false,
        video.watchSourceForStorage ??
            (account == null ? null : WatchVideoAccount.fromServer(account)),
        isShort: video.isShort,
        serverHistoryId: fromServerHistory ? video.videoId : null);
  }

  /// Only call for a public, non-account API listing.
  static Video fromPublicListing(Video video) =>
      video.watchSource == null && !video.hasRestrictedWatchVisibility
          ? video.copyWith(isListed: true)
          : video;

  static Video bind(Video video, Server? account) => account == null
      ? video
      : video.copyWith(watchSource: WatchVideoAccount.fromServer(account));

  /// A playlist member of unknown visibility stays on its recorded account
  /// until that account confirms the exact recording is public.
  static Video bindProvisionalPlaylistMember(Video video, Server account) {
    if (video.watchSource != null || video.canRoutePublicly) return video;
    if (video.hasRestrictedWatchVisibility) {
      return bind(video, account);
    }
    return video.copyWith(
        watchSource: WatchVideoAccount._(account.profileId, account.accountId,
            WatchVideoAccount._hashEndpoint(account),
            isProvisionalPlaylistOrigin: true));
  }

  Video applyTo(Video video) {
    if (isShort && !video.isShort) video = video.copyWith(isShort: true);
    if (source != null) {
      if (video.videoId == _serverHistoryId &&
          !video.downloadPlaybackOnly &&
          video.canRoutePublicly) {
        return video;
      }
      return video.copyWith(
          watchSource:
              video.hasRestrictedWatchVisibility ? source!.asBound() : source);
    }
    return publicContent ? fromPublicListing(video) : video;
  }
}
