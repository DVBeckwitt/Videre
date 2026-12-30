import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/comments/models/comment.dart';
import 'package:clipious/comments/models/video_comments.dart';
import 'package:clipious/comments/states/comments.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_io.dart';

import '../support/media_companion_transport.dart';

const _first = 'aaaaaaaaaaa';
const _second = 'bbbbbbbbbbb';
const _accountUrl = 'https://instance.example';
const _account = Server(url: _accountUrl, id: 'main');

http.Response _page(Uri uri, {String? text, String? next, int? total}) {
  final comments = [
    if (text != null)
      Comment('Author', [], 'channel', '/channel/channel', false, text, 'today',
          1, text, false, null, null),
  ];
  final page = VideoComments(total, uri.pathSegments.last, next, comments);
  return http.Response(jsonEncode(page), 200);
}

Iterable<String> _texts(VideoComments page) =>
    page.comments.map((comment) => comment.content);

Service _api(FutureOr<http.Response> Function(Uri uri) handler) {
  final client = MockClient((request) async => handler(request.url));
  addTearDown(client.close);
  return Service(httpClient: client);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String path;
  Future<void> openDatabase() async {
    db = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
    await db.getProfiles();
  }

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('videre-comments-');
    path = '${directory.path}/comments.db';
    await openDatabase();
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });
    await db.upsertServer(_account);
  });

  test('reopening restores loaded Top pages, New and replies without HTTP',
      () async {
    final requests = <Uri>[];
    final online = _api((uri) {
      requests.add(uri);
      return switch ((
        uri.queryParameters['sort_by'],
        uri.queryParameters['continuation']
      )) {
        ('new', _) => _page(uri, text: 'Newest'),
        (_, 'next') => _page(uri, text: 'More', next: 'unread'),
        (_, 'reply') => _page(uri, text: 'Reply'),
        _ => _page(uri, text: 'First', next: 'next', total: 9),
      };
    });

    await online.getComments(_first, source: 'youtube', sortBy: 'top');
    await online.getComments(_first, sortBy: 'top', continuation: 'next');
    await online.getComments(_first, sortBy: 'new');
    await online.getComments(_first, continuation: 'reply');
    expect(requests, hasLength(4));

    await db.close();
    await openDatabase();
    var reopenedRequests = 0;
    final reopened = _api((uri) {
      reopenedRequests++;
      return _page(uri, text: 'Unexpected request');
    });
    final top = await reopened.getComments(_first);
    expect(_texts(top), ['First', 'More']);
    expect(top.commentCount, 9);
    expect(top.continuation, 'unread');
    expect(
        _texts(await reopened.getComments(_first, sortBy: 'new')), ['Newest']);
    expect(_texts(await reopened.getComments(_first, continuation: 'reply')),
        ['Reply']);
    expect(reopenedRequests, 0);
  });

  test('a cold comment request starts while the database is busy', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final write = (db as SembastSqfDb).db.transaction((_) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    var calls = 0;
    final api = _api((uri) {
      calls++;
      return _page(uri, text: 'Loaded');
    });
    final pending = api.getComments(_first);
    await pumpEventQueue();
    final whileBusy = calls;
    release.complete();
    await write;
    expect(_texts(await pending), ['Loaded']);
    expect(whileBusy, 1);
    expect(_texts(await api.getComments(_first)), ['Loaded']);
    expect(calls, 1);
  });

  test('an early transport failure reaches the caller and can be retried',
      () async {
    var calls = 0;
    final api = _api((uri) {
      if (++calls == 1) throw http.ClientException('Offline');
      return _page(uri, text: 'Retried');
    });
    await expectLater(
        api.getComments(_first), throwsA(isA<http.ClientException>()));
    expect(_texts(await api.getComments(_first)), ['Retried']);
    expect(calls, 2);
  });

  test('clearing history while a cold response loads prevents retention',
      () async {
    final response = Completer<http.Response>();
    final started = Completer<Uri>();
    final api = _api((uri) {
      if (started.isCompleted) return _page(uri, text: 'Fresh');
      started.complete(uri);
      return response.future;
    });
    final pending = api.getComments(_first);
    final uri = await started.future;
    await db.deleteLocalHistory(_first);
    response.complete(_page(uri, text: 'Retired'));
    await pending;
    expect(_texts(await api.getComments(_first)), ['Fresh']);
  });

  test('opening the comments panel while its preview loads shares the request',
      () async {
    final response = Completer<http.Response>();
    final pending = Completer<Uri>();
    var calls = 0;
    final api = _api((uri) {
      calls++;
      if (!pending.isCompleted) pending.complete(uri);
      return response.future;
    });
    final video = Video(
        videoId: _first, watchSource: WatchVideoAccount.fromServer(_account));
    final preview =
        api.getPlaybackComments(video, source: 'youtube', sortBy: 'top');
    final panel =
        api.getPlaybackComments(video, source: 'youtube', sortBy: 'top');
    response.complete(_page(await pending.future, text: 'Shared'));

    for (final page in await Future.wait([preview, panel])) {
      expect(_texts(page), ['Shared']);
    }
    expect(calls, 1);
  });

  test('shared preview and panel reject comments for a different video',
      () async {
    var calls = 0;
    final previous = service;
    service = _api((uri) {
      if (++calls == 1) {
        return _page(uri.resolve(_second), text: 'Wrong', next: 'wrong-page');
      }
      final page =
          jsonDecode(_page(uri, text: 'Retried').body) as Map<String, dynamic>;
      page.remove('videoId');
      return http.Response(jsonEncode(page), 200);
    });
    addTearDown(() => service = previous);
    final video = Video(
        videoId: _first, watchSource: WatchVideoAccount.fromServer(_account));
    final preview = CommentsCubit.forVideo(video, sortBy: 'top');
    addTearDown(preview.close);
    final panel =
        CommentsCubit.forVideo(video, sortBy: 'top', topPreview: preview);
    addTearDown(panel.close);

    final results = await Future.wait([
      for (final cubit in [preview, panel])
        cubit.stream.firstWhere((state) => !state.loadingComments),
    ]);
    expect(calls, 1);
    for (final state in results) {
      expect(state.comments.comments, isEmpty);
      expect(state.continuation, isNull);
      expect(state.error, isNotEmpty);
    }
    await panel.getComments();
    expect(panel.state.error, isEmpty);
    expect(panel.state.comments.videoId, _first);
    expect(_texts(panel.state.comments), ['Retried']);
    await preview.getComments();
    expect(_texts(preview.state.comments), ['Retried']);
    expect(calls, 2);
  });

  test('a late response cannot replace the newly reopened video', () async {
    final started = Completer<void>();
    final latePage = Completer<http.Response>();
    final requests = <String>[];
    late Uri firstUri;
    final api = _api((uri) async {
      final id = uri.pathSegments.last;
      requests.add(id);
      if (requests.length == 1) {
        firstUri = uri;
        started.complete();
        return latePage.future;
      }
      return _page(uri, text: 'Current $id');
    });
    final original = api.getComments(_first);
    await started.future;
    expect(_texts(await api.getComments(_second)), ['Current $_second']);
    expect(_texts(await api.getComments(_first)), ['Current $_first']);
    latePage.complete(_page(firstUri, text: 'Obsolete'));
    await original;
    expect(_texts(await api.getComments(_first)), ['Current $_first']);
    expect(requests, [_first, _second, _first]);
  });

  test('failed requests retry and a successful empty page is retained',
      () async {
    var calls = 0;
    final api = _api((uri) {
      calls++;
      return calls == 1
          ? http.Response('{"error":"Unavailable"}', 503)
          : _page(uri, total: 0);
    });
    await expectLater(
        api.getComments(_first),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'statusCode', 503)));
    expect((await api.getComments(_first)).commentCount, 0);
    expect((await api.getComments(_first)).comments, isEmpty);
    expect(calls, 2);
  });

  test('mixed reply pages keep readable text and malformed pages can retry',
      () async {
    final requests = <String?>[];
    var failNext = true;
    final api = _api((uri) {
      final cursor = uri.queryParameters['continuation'];
      requests.add(cursor);
      if (cursor == 'reply') {
        final page = jsonDecode(
            _page(uri, text: 'Readable reply', next: 'more', total: 12).body);
        (page['comments'] as List).insertAll(0, [
          null,
          {'content': 42}
        ]);
        return http.Response(jsonEncode(page), 200);
      }
      expect(cursor, 'more');
      if (failNext) {
        failNext = false;
        return http.Response('{"comments":[null]}', 200);
      }
      return _page(uri, text: 'Recovered reply');
    });

    final first = await api.getComments(_first, continuation: 'reply');
    expect(_texts(first), ['Readable reply']);
    expect(first.commentCount, 12);
    expect(first.continuation, 'more');
    await expectLater(
        api.getComments(_first, continuation: 'more'), throwsFormatException);
    final retained = await api.getComments(_first, continuation: 'reply');
    expect(_texts(retained), ['Readable reply']);
    expect(retained.continuation, 'more');
    await api.getComments(_first, continuation: 'more');
    final complete = await api.getComments(_first, continuation: 'reply');
    expect(_texts(complete), ['Readable reply', 'Recovered reply']);
    expect(complete.commentCount, 12);
    expect(complete.continuation, isNull);
    expect(requests, ['reply', 'more', 'more']);
  });

  test('accounts on the same instance keep their own comments', () async {
    const secondAccount = Server(url: _accountUrl, id: 'other');
    await db.upsertServer(secondAccount);
    final recording = Video(
        videoId: _first, watchSource: WatchVideoAccount.fromServer(_account));
    var calls = 0;
    final api = _api((uri) => _page(uri, text: 'Thread ${++calls}'));
    expect(_texts(await api.getPlaybackComments(recording)), ['Thread 1']);
    await db.useServer(secondAccount);
    expect(_texts(await api.getComments(_first)), ['Thread 2']);
    expect(_texts(await api.getComments(_first)), ['Thread 2']);
    await db.deleteServerById(_account);
    await expectLater(
        api.getPlaybackComments(recording), throwsA(isStateError));
    expect(calls, 2);
  });

  test('switching the browse instance preserves a mounted comment route',
      () async {
    const other = Server(url: 'https://other.example', id: 'other');
    await db.upsertServer(other);
    final mounted = Video(
        videoId: _first,
        playbackConnection:
            BackendPlayback(db.getAccount(_account.accountId)!));
    final requests = <(String, String?)>[];
    final api = _api((uri) {
      final continuation = uri.queryParameters['continuation'];
      requests.add((uri.host, continuation));
      return _page(uri,
          text: continuation ?? 'Top',
          next: continuation == null ? 'next-on-owner' : null);
    });
    final first = await api.getPlaybackComments(mounted);
    await db.useServer(other);
    api.clearSessionCaches();
    final next = await api.getPlaybackComments(mounted,
        continuation: first.continuation);
    expect(_texts(next), ['next-on-owner']);
    expect(requests,
        [('instance.example', null), ('instance.example', 'next-on-owner')]);

    await db.deleteServerById(_account);
    await expectLater(api.getPlaybackComments(mounted), throwsA(isStateError));
    expect(requests, hasLength(2));
  });

  for (final approve in [true, false]) {
    test(
        'pinned comments survive companion ${approve ? 'approval' : 'revocation'}',
        () async {
      mockMediaCompanionTransport();
      const pinned = Server(url: 'https://eu.yt.chocolatemoo53.com', id: 'eu');
      const host = 'https://eu.yt-comp1.chocolatemoo53.com';
      await db.upsertServer(pinned);
      await db.useServer(_account);
      if (!approve) {
        await db.setMediaCompanionOrigins(pinned, {host}, enabled: true);
      }
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(pinned)));
      final activity = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final route = BackendPlayback(activity.primary, activityRoute: activity);
      final video = Video(videoId: _first, playbackConnection: route);
      final requests = <(String, String?)>[];
      final api = _api((uri) {
        final cursor = uri.queryParameters['continuation'];
        requests.add((uri.origin, cursor));
        return cursor == null
            ? _page(uri, text: 'First', next: 'more')
            : _page(uri, text: 'Second');
      });
      final first = await api.getPlaybackComments(video);
      final saved =
          await db.setMediaCompanionOrigins(pinned, {host}, enabled: approve);
      expect(route.isAdmitted(db), isFalse);
      expect(
          _texts(await api.getPlaybackComments(video,
              continuation: first.continuation)),
          ['Second']);
      expect(_texts(await api.getPlaybackComments(video)), ['First', 'Second']);
      await db.upsertServer(saved.copyWith(customHeaders: {'X-Test': 'new'}));
      await expectLater(api.getPlaybackComments(video), throwsA(isStateError));
      expect(requests, [(pinned.url, null), (pinned.url, 'more')]);
    });
  }

  test('temporary companion routes retain separate comment visits', () async {
    final selector = BackendSelector(
        'PREFS',
        const [
          BackendOption('0', 'Saved backend'),
          BackendOption('1', 'First temporary backend'),
          BackendOption('2', 'Second temporary backend'),
        ],
        preferenceField: 'current_companion');
    await db.upsertServer(selector.withSelection(
        _account.copyWith(url: 'https://yt.chocolatemoo53.com'), '0'));

    Video onBackend(String value) => Video(
          videoId: _first,
          playbackConnection:
              BackendPlayback.manual(db.getAccount(_account.accountId)!, value),
        );

    final requests = <(String?, String?)>[];
    final client = MockClient((request) async {
      final companion = selector
          .selectedValue(_account.copyWith(customHeaders: request.headers));
      final cursor = request.url.queryParameters['continuation'];
      requests.add((companion, cursor));
      return _page(request.url,
          text: cursor == null ? 'Top on $companion' : 'More on $companion',
          next: cursor == null ? 'next-on-$companion' : null);
    });
    addTearDown(client.close);
    final first = onBackend('1');
    final online = Service(httpClient: client);
    final top = await online.getPlaybackComments(first);
    expect(top.continuation, 'next-on-1');
    await online.getPlaybackComments(first, continuation: top.continuation);

    await db.close();
    await openDatabase();
    final reopened = Service(httpClient: client);
    expect(_texts(await reopened.getPlaybackComments(onBackend('1'))),
        ['Top on 1', 'More on 1']);
    expect(requests, [('1', null), ('1', 'next-on-1')]);

    final previous = service;
    service = reopened;
    addTearDown(() => service = previous);
    final preview =
        CommentsCubit.forVideo(first, sortBy: 'top', initialPage: top);
    addTearDown(preview.close);
    final same = CommentsCubit.forVideo(onBackend('1'),
        sortBy: 'top', topPreview: preview);
    addTearDown(same.close);
    expect(same.state.loadingComments, isFalse);
    expect(same.state.continuation, 'next-on-1');

    final second = onBackend('2');
    final panel =
        CommentsCubit.forVideo(second, sortBy: 'top', topPreview: preview);
    addTearDown(panel.close);
    expect(panel.state.comments.comments, isEmpty);
    expect(panel.state.continuation, isNull);
    final loaded =
        await panel.stream.firstWhere((state) => !state.loadingComments);
    expect(_texts(loaded.comments), ['Top on 2']);
    expect(loaded.continuation, 'next-on-2');
    final secondTop = await reopened.getPlaybackComments(second);
    expect(secondTop.continuation, 'next-on-2');
    expect(_texts(secondTop), ['Top on 2']);
    expect(requests.last, ('2', null));
    expect(_texts(await reopened.getPlaybackComments(second)), ['Top on 2']);
    expect(requests, hasLength(3));
    expect(selector.selectedValue(db.getAccount(_account.accountId)!), '0');

    final saved = db.getAccount(_account.accountId)!;
    await db.upsertServer(saved
        .copyWith(customHeaders: {...saved.customHeaders, 'X-Test': 'new'}));
    await expectLater(
        reopened.getPlaybackComments(second), throwsA(isStateError));
    expect(requests, hasLength(3));
    expect(_texts(await reopened.getPlaybackComments(onBackend('2'))),
        ['Top on 2']);
    expect(requests, hasLength(4));
  });

  test('only a normal browsing switch preserves an in-flight mounted page',
      () async {
    const other = Server(url: 'https://other.example', id: 'other');
    await db.upsertServer(other);
    final mounted = Video(
        videoId: _first,
        playbackConnection:
            BackendPlayback(db.getAccount(_account.accountId)!));
    final firstRequest = Completer<Uri>();
    final lateFirst = Completer<http.Response>();
    final secondRequest = Completer<Uri>();
    final lateSecond = Completer<http.Response>();
    final api = _api((uri) {
      if (!firstRequest.isCompleted) {
        firstRequest.complete(uri);
        return lateFirst.future;
      }
      secondRequest.complete(uri);
      return lateSecond.future;
    });

    final first = api.getPlaybackComments(mounted);
    final firstUri = await firstRequest.future;
    api.clearSessionCaches(keepMountedComments: true);
    await db.useServer(other);
    lateFirst.complete(_page(firstUri, text: 'Top on A', next: 'page-two'));
    expect(_texts(await first), ['Top on A']);

    final pending = api.getPlaybackComments(mounted, continuation: 'page-two');
    final secondUri = await secondRequest.future;
    expect(firstUri.host, 'instance.example');
    expect(secondUri.host, 'instance.example');
    api.clearSessionCaches();
    lateSecond.complete(_page(secondUri, text: 'Obsolete after reset'));
    await expectLater(pending, throwsA(isStateError));
  });

  test('changing account access invalidates the saved comment thread',
      () async {
    const header = 'x-fixture-session';
    const original = 'fixture-original';
    const replacement = 'fixture-replacement';
    final requests = <String?>[];
    final client = MockClient((request) async {
      final session = request.headers[header];
      requests.add(session);
      return _page(request.url, text: 'Thread for $session');
    });
    addTearDown(client.close);
    await db.upsertServer(db
        .getAccount(_account.accountId)!
        .copyWith(customHeaders: {header: original}));
    expect(_texts(await Service(httpClient: client).getComments(_first)),
        ['Thread for $original']);

    await db.upsertServer(db
        .getAccount(_account.accountId)!
        .copyWith(customHeaders: {header: replacement}));
    await db.close();
    await openDatabase();

    final reopened = Service(httpClient: client);
    expect(_texts(await reopened.getComments(_first)),
        ['Thread for $replacement']);
    expect(_texts(await reopened.getComments(_first)),
        ['Thread for $replacement']);
    expect(requests, [original, replacement]);
  });

  test('comments with no-store are not retained across reopening', () async {
    var calls = 0;
    final client = MockClient((request) async {
      final page = _page(request.url, text: 'Thread ${++calls}');
      return http.Response(page.body, 200,
          headers: {'cache-control': 'private, no-store'});
    });
    addTearDown(client.close);
    expect(_texts(await Service(httpClient: client).getComments(_first)),
        ['Thread 1']);

    await db.close();
    await openDatabase();

    expect(_texts(await Service(httpClient: client).getComments(_first)),
        ['Thread 2']);
    expect(calls, 2);
  });
}
