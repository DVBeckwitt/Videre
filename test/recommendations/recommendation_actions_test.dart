import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart' as globals;
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/search/states/search.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/states/add_to_playlist.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _LibraryService extends Service {
  final playlists = <String, Playlist>{
    'local:chosen': const Playlist(
        title: 'Chosen', playlistId: 'local:chosen', author: '', videoCount: 0),
    'local:likes': const Playlist(
        title: likePlaylistName,
        playlistId: 'local:likes',
        author: '',
        videoCount: 0),
  };
  bool fail = false;
  bool unavailable = false;
  int login = 0;
  int reads = 0;
  final additions = <String>[];
  final deletions = <(String, String)>[];
  Future<void> Function()? beforeAdd;
  Future<void> Function()? afterCreate;

  @override
  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async {
    reads++;
    final owner = login;
    return AccountPlaylistPage(playlists.values.toList(),
        source: null,
        isCurrent: () => owner == login,
        unavailable: unavailable);
  }

  @override
  Future<String?> createPlayList(String name, String type) async {
    playlists['local:created'] = Playlist(
        title: name, playlistId: 'local:created', author: '', videoCount: 0);
    await afterCreate?.call();
    return 'local:created';
  }

  @override
  Future<void> deleteUserPlaylistVideo(String playListId, String indexId,
      {IDbClient? database, Server? serverOverride}) async {
    deletions.add((playListId, indexId));
    final previous = playlists[playListId]!;
    final videos = previous.videos.where((v) => v.indexId != indexId).toList();
    playlists[playListId] =
        previous.copyWith(videos: videos, videoCount: videos.length);
  }

  @override
  Future<void> addVideoToPlaylist(String playListId, String videoId,
      {Video? video}) async {
    additions.add(playListId);
    await beforeAdd?.call();
    if (fail) throw StateError('Fixture save failed');
    final previous = playlists[playListId]!;
    if (!previous.videos.any((item) => item.videoId == videoId)) {
      playlists[playListId] = previous.copyWith(
          videos: [...previous.videos, video!],
          videoCount: previous.videoCount + 1);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('videre/recommendations');
  const video =
      Video(videoId: 'abcdefghijk', title: 'A video', author: 'A creator');
  late SembastSqfDb database;
  late _LibraryService library;
  late List<Map<Object?, Object?>> calls;

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    globals.db = database;
    globals.service = library = _LibraryService();
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final request = call.arguments as Map<Object?, Object?>;
      calls.add(request);
      return {
        'state': {
          'schemaVersion': 1,
          'domain': request['domain'],
          'totalInteractions': calls.length,
        },
        'ranked': <Object?>[],
        'summary': <String, Object?>{},
      };
    });
  });

  tearDown(() async {
    await RecommendationService.flushPending();
    RecommendationService.forgetProfile(database, database.profileId);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await database.close();
  });

  test('submitted video search learns, typing and disabled history do not',
      () async {
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final search = SearchCubit(SearchState.init(query: 'space'), settings);
    try {
      expect(calls, isEmpty);
      await search.search('space');
      expect(calls, hasLength(1));
      final event = (calls.single['events'] as List).single as Map;
      expect(event['type'], 'search');
      expect(event['query'], 'space');
      await settings.setUseSearchHistory(false);
      await search.search('space');
      expect(calls, hasLength(1));
    } finally {
      await search.close();
      await settings.close();
      await app.close();
    }
  });

  test('successful explicit playlist save learns once, repeated save does not',
      () async {
    final cubit = AddToPlaylistCubit(
        const AddToPlaylistController('abcdefghijk'),
        video: video);
    try {
      await cubit.onReady();
      expect(calls, isEmpty);
      await cubit.addToPlaylist('local:chosen');
      expect(calls, hasLength(1));
      expect(((calls.single['events'] as List).single as Map)['type'], 'save');
      await cubit.saveVideoToPlaylist('local:chosen');
      expect(calls, hasLength(1));
    } finally {
      await cubit.close();
    }
  });

  test('failed save does not train and explicit like has its own signal',
      () async {
    final cubit = AddToPlaylistCubit(
        const AddToPlaylistController('abcdefghijk'),
        video: video);
    try {
      await cubit.onReady();
      library.fail = true;
      await expectLater(cubit.addToPlaylist('local:chosen'), throwsStateError);
      expect(calls, isEmpty);
      library.fail = false;
      await cubit.toggleLike();
      expect(calls, hasLength(1));
      expect(((calls.single['events'] as List).single as Map)['type'], 'like');
    } finally {
      await cubit.close();
    }
  });

  Future<AddToPlaylistCubit> ready() async {
    final cubit = AddToPlaylistCubit(AddToPlaylistController(video.videoId),
        video: video);
    addTearDown(() async {
      if (!cubit.isClosed) await cubit.close();
    });
    await cubit.onReady();
    return cubit;
  }

  test('Like stays disabled through the write and ignores overlapping taps',
      () async {
    final cubit = await ready();
    final started = Completer<void>();
    final finish = Completer<void>();
    library.beforeAdd = () {
      if (!started.isCompleted) started.complete();
      return finish.future;
    };
    final readyStates = cubit.stream.where((state) => !state.loading).toList();
    final first = cubit.toggleLike();
    await started.future;
    final disabled = cubit.state.loading;
    final second = cubit.toggleLike();
    final refresh = cubit.onReady();
    finish.complete();
    await Future.wait([first, second, refresh]);
    await cubit.close();
    expect(disabled, isTrue);
    expect(library.additions, ['local:likes']);
    expect(library.deletions, isEmpty);
    expect(calls, hasLength(1));
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.isVideoLiked, isTrue);
    expect(cubit.state.playListCount, 1);
    expect(await readyStates, [cubit.state]);
  });

  test('failed Like leaves the original membership available for retry',
      () async {
    final cubit = await ready();
    library.fail = true;
    await expectLater(cubit.toggleLike(), throwsStateError);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.isVideoLiked, isFalse);
    expect(calls, isEmpty);
    library.fail = false;
    await cubit.toggleLike();
    expect(cubit.state.isVideoLiked, isTrue);
    expect(calls, hasLength(1));
  });

  test('a stale Like button cannot target the newly selected login', () async {
    final cubit = await ready();
    library.login++;
    await cubit.toggleLike();
    expect(library.additions, isEmpty);
    expect(cubit.state.playlists, isEmpty);
    expect(cubit.accountListUnavailable, isTrue);
    await cubit.onReady();
    expect(cubit.accountListUnavailable, isFalse);
    expect(cubit.listOwnerCurrent?.call(), isTrue);
  });

  test('Like cannot follow a new login after creating its playlist', () async {
    library.playlists.remove('local:likes');
    final cubit = await ready();
    library.afterCreate = () async {
      library.login++;
      library.playlists.clear();
      library.playlists['another'] = const Playlist(
          title: likePlaylistName,
          playlistId: 'another',
          author: '',
          videoCount: 0);
    };
    await cubit.toggleLike();
    expect(library.additions, isEmpty);
    expect(calls, isEmpty);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.playlists, isEmpty);
  });

  test('Like cannot cross profiles during playlist creation', () async {
    final original = database.profileId;
    final other = await database.createProfile('Other');
    library.playlists.remove('local:likes');
    final cubit = await ready();
    library.afterCreate = () => database.useProfile(other.id);
    try {
      await cubit.toggleLike();
      expect(library.additions, isEmpty);
      expect(calls, isEmpty);
      expect(cubit.state.playlists, isEmpty);
    } finally {
      await database.useProfile(original);
    }
  });

  test('Like creates only when the account listing is available', () async {
    library.playlists.remove('local:likes');
    library.unavailable = true;
    final cubit = await ready();
    await cubit.toggleLike();
    expect(library.playlists, isNot(contains('local:created')));
    library.unavailable = false;
    library.reads = 0;
    await cubit.toggleLike();
    expect(library.additions, ['local:created']);
    expect(library.reads, 2);
    expect(cubit.state.isVideoLiked, isTrue);
  });

  test('existing local Likes still work during an account listing outage',
      () async {
    library.unavailable = true;
    final cubit = await ready();
    await cubit.toggleLike();
    expect(library.additions, ['local:likes']);
    expect(cubit.state.isVideoLiked, isTrue);
    expect(cubit.accountListUnavailable, isTrue);
  });

  test('Unlike removes the first server occurrence and counts each list once',
      () async {
    final likes = library.playlists.remove('local:likes')!;
    library.playlists['server'] = likes.copyWith(playlistId: 'server', videos: [
      video.copyWith(indexId: 'first'),
      video.copyWith(indexId: 'second'),
    ]);
    final cubit = await ready();
    expect(cubit.state.playListCount, 1);
    await cubit.toggleLike();
    expect(library.deletions, [('server', 'first')]);
    expect(cubit.state.isVideoLiked, isTrue);
    expect(cubit.state.playListCount, 1);
    expect(calls, isEmpty);
  });
}
