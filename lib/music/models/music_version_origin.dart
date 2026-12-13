import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../videos/models/watch_video_selection.dart';

/// Origin of a local recording choice. Only local storage may restore this
/// value. Remote metadata cannot claim that a song was repaired or pinned.
class MusicVersionOrigin {
  final String? originalId;
  final String? _scope;
  bool get manual => originalId == null;
  bool get publiclyListed => _scope == 'public';

  const MusicVersionOrigin.manual()
      : originalId = null,
        _scope = null;
  const MusicVersionOrigin._(this.originalId, this._scope);

  factory MusicVersionOrigin.automatic(String id,
          {required bool publiclyListed, WatchVideoAccount? account}) =>
      MusicVersionOrigin._(
          id,
          account != null
              ? _fingerprint(account)
              : publiclyListed
                  ? 'public'
                  : null);

  static String _fingerprint(WatchVideoAccount account) => sha256
      .convert(utf8.encode(jsonEncode(account.asBound().toJson())))
      .toString();

  bool admitsAccount(WatchVideoAccount account) =>
      _scope == _fingerprint(account);
  bool sameOriginal(MusicVersionOrigin? other) =>
      other != null && originalId == other.originalId && _scope == other._scope;

  Object encode() => manual ? 'manual' : [originalId, _scope];

  static final _id = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  static MusicVersionOrigin? decode(Object? value, String currentId) {
    if (value == 'manual') return const MusicVersionOrigin.manual();
    if (value case [final String id, final String? scope]
        when id != currentId &&
            _id.stringMatch(id) == id &&
            (scope == null ||
                scope == 'public' ||
                _digest.stringMatch(scope) == scope)) {
      return MusicVersionOrigin._(id, scope);
    }
    return null;
  }
}
