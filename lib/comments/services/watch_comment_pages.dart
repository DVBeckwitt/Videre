import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sembast/sembast.dart';
import 'package:uuid/uuid.dart';

import '../../settings/models/db/server.dart';
import '../../utils/sembast_sqflite_database.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/comment.dart';
import '../models/video_comments.dart';

/// The YouTube thread retained for the last opened Watch video in a profile.
class WatchCommentPages {
  WatchCommentPages(SembastSqfDb database)
      : _owner = database.forProfile(database.profileId);

  final SembastSqfDb _owner;

  bool mayHaveThread(String videoId) =>
      _owner.watchCommentPagesStore
          .record('active')
          .getSync(_owner.db)?['videoId'] ==
      videoId;

  Future<String?> open(
      Server savedAccount, Server requestAccount, String videoId,
      {required bool Function() isCurrent}) async {
    if (!_owner.isProfileAvailable || !isCurrent()) return null;
    final account = WatchVideoAccount.fromServer(savedAccount);
    if (WatchVideoAccount.fromServer(requestAccount) != account) return null;
    final access = connectionKey(savedAccount);
    final request = connectionKey(requestAccount);
    final store = _owner.watchCommentPagesStore;
    try {
      return await _owner.db.transaction((txn) async {
        final header = await store.record('active').get(txn);
        if (!_owner.isProfileAvailable ||
            !isCurrent() ||
            !_hasAccess(account, access)) {
          return null;
        }
        final generation = header?['generation'];
        if (generation is String &&
            generation.isNotEmpty &&
            header?['videoId'] == videoId &&
            WatchVideoAccount.tryParse(header?['account']) == account &&
            header?['access'] == access &&
            (header?['request'] ?? header?['access']) == request) {
          return generation;
        }
        final next = const Uuid().v4();
        await store.delete(txn);
        await store.record('active').put(txn, {
          'account': account.toJson(),
          'access': access,
          'request': request,
          'videoId': videoId,
          'generation': next,
        });
        if (!isCurrent()) throw const _CommentsChanged();
        return next;
      });
    } on _CommentsChanged {
      return null;
    }
  }

  // Keep a fingerprint of access settings and routing cookies. A temporary
  // backend choice belongs to the request; the saved account grants retention.
  static String connectionKey(Server server) => sha256
      .convert(utf8.encode(jsonEncode([
        server.gatewayEnabled,
        server.authToken,
        server.sidCookie,
        SplayTreeMap<String, String>.of(server.customHeaders),
      ])))
      .toString();

  bool _hasAccess(WatchVideoAccount? account, Object? expected) {
    final server = account?.resolve(_owner);
    return server != null && connectionKey(server) == expected;
  }

  // A reply's initial continuation and subsequent page tokens use the same
  // request coordinates as the instance API. Null identifies the first page.
  String _pageKey(String sort, String? continuation) =>
      sha256.convert(utf8.encode(jsonEncode([sort, continuation]))).toString();

  VideoComments? read(String generation, String sort, String? continuation) {
    if (!_owner.isProfileAvailable) return null;
    final store = _owner.watchCommentPagesStore;
    final header = store.record('active').getSync(_owner.db);
    final videoId = header?['videoId'];
    if (header?['generation'] != generation ||
        videoId is! String ||
        !_hasAccess(WatchVideoAccount.tryParse(header?['account']),
            header?['access'])) {
      return null;
    }

    final consumed = <String>{};
    final comments = <Comment>[];
    int? count;
    var found = false;
    var cursor = continuation;
    while (true) {
      final row = store.record(_pageKey(sort, cursor)).getSync(_owner.db);
      final encoded = row?['page'];
      if (encoded is! String) break;
      try {
        final json = jsonDecode(encoded);
        if (json is! Map<String, dynamic> || json['comments'] is! List) break;
        final page = VideoComments.fromJson(json);
        if (page.videoId != null && page.videoId != videoId) break;
        found = true;
        comments.addAll(page.comments);
        count = page.commentCount ?? count;
        if (cursor != null) consumed.add(cursor);
        cursor = page.continuation;
        if (cursor == null ||
            cursor.trim().isEmpty ||
            consumed.contains(cursor)) {
          cursor = null;
          break;
        }
      } on FormatException {
        break;
      } on TypeError {
        break;
      }
    }
    return found
        ? VideoComments(count, videoId, cursor, comments,
            consumedContinuations: consumed)
        : null;
  }

  Future<void> save(
      String generation, String sort, String? continuation, VideoComments page,
      {required bool Function() isCurrent}) async {
    if (!_owner.isProfileAvailable || !isCurrent()) return;
    final store = _owner.watchCommentPagesStore;
    try {
      await _owner.db.transaction((txn) async {
        final header = await store.record('active').get(txn);
        if (!_owner.isProfileAvailable ||
            !isCurrent() ||
            header?['generation'] != generation ||
            (page.videoId != null && page.videoId != header?['videoId']) ||
            !_hasAccess(WatchVideoAccount.tryParse(header?['account']),
                header?['access'])) {
          return;
        }
        await store
            .record(_pageKey(sort, continuation))
            .put(txn, {'page': jsonEncode(page)});
        if (!isCurrent()) throw const _CommentsChanged();
      });
    } on _CommentsChanged {
      // Roll back a response whose source changed during the write.
    }
  }
}

class _CommentsChanged implements Exception {
  const _CommentsChanged();
}
