import 'dart:async';

import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/sharelink.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_share_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _ShareDb implements IDbClient {
  _ShareDb(this.selected);

  Server selected;
  Completer<Server>? lookup;
  SettingsValue? sharingInstance;

  @override
  SettingsValue? getSettings(String name) =>
      sharingInstance?.name == name ? sharingInstance : null;

  @override
  String profileId = 'default';

  @override
  IDbClient forProfile(String id) => this;

  @override
  Future<Server> getCurrentlySelectedServer() =>
      lookup?.future ?? Future.value(selected);

  @override
  Server? getAccount(String accountId) =>
      selected.accountId == accountId ? selected : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _ShareApp extends AppCubit {
  _ShareApp(Server server) : super(AppState(0, server, HomeLayout())) {
    intentDataStreamSubscription = const Stream<void>.empty().listen((_) {});
  }

  @override
  void onReady() {}

  @override
  void initState() {}
}

class _SharePlayer implements PlayerCubit {
  _SharePlayer(Video video)
      : state = PlayerState.init([video]).copyWith(
            currentlyPlaying: video,
            position: const Duration(minutes: 1, seconds: 23));

  @override
  Stream<PlayerState> get stream => const Stream.empty();

  @override
  PlayerState state;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  const video = Video(videoId: 'dQw4w9WgXcQ');
  final channel = Channel('Channel', 'UC_kRDKYrUlrbtrSiyu5Tflg', '', null, [],
      0, null, null, false, null, '', null, null);
  const server = Server(
      url: 'https://selected.example:8443/invidious/',
      inUse: true,
      authToken: 'private-token',
      sidCookie: 'private-cookie',
      customHeaders: {'Authorization': 'private-header'});

  test('video and music links retain selected instance and timestamp', () {
    final song = const MusicTrack(
        videoId: 'dQw4w9WgXcQ', title: 'Song', artists: ['Artist']).toVideo();
    for (final item in [video, song]) {
      expect(item.getInvidiousLink(server, 83).toString(),
          'https://selected.example:8443/invidious/watch?v=dQw4w9WgXcQ&t=83');
      expect(item.getInvidiousLink(server, null).queryParameters,
          {'v': 'dQw4w9WgXcQ'});
      expect(item.getYoutubeLink(83).toString(),
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=83');
      expect(item.getYoutubeLink(null).toString(),
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    }
  });

  test('channel links retain selected instance and omit video timestamps', () {
    expect(channel.getInvidiousLink(server, 83).toString(),
        'https://selected.example:8443/invidious/channel/UC_kRDKYrUlrbtrSiyu5Tflg');
    expect(channel.getYoutubeLink(83).toString(),
        'https://www.youtube.com/channel/UC_kRDKYrUlrbtrSiyu5Tflg');
  });

  test('public playlists share either origin without video timestamps', () {
    const playlist = PublicPlaylistShareLinks('PLshare_test');
    expect(playlist.getInvidiousLink(server, 83).toString(),
        'https://selected.example:8443/invidious/playlist?list=PLshare_test');
    expect(playlist.getYoutubeLink(83).toString(),
        'https://www.youtube.com/playlist?list=PLshare_test');
  });

  test('links never carry credentials or request query data', () {
    final private = server.copyWith(
        url:
            'https://user:password@selected.example/base?token=secret#private');
    final link = video.getInvidiousLink(private, 0);
    expect(link.toString(),
        'https://selected.example/base/watch?v=dQw4w9WgXcQ&t=0');
  });

  test('metadata cannot inject a destination or extra query parameters', () {
    const untrusted = Video(videoId: 'id&next=https://youtube.com/watch');
    final link = untrusted.getInvidiousLink(server, null);
    expect(link.origin, 'https://selected.example:8443');
    expect(link.queryParameters, {'v': untrusted.videoId});
    final youtube = untrusted.getYoutubeLink(null);
    expect(youtube.origin, 'https://www.youtube.com');
    expect(youtube.queryParameters, {'v': untrusted.videoId});
    final untrustedChannel = Channel.fromJson({
      ...channel.toJson(),
      'authorId': '../redirect?url=https://youtube.com',
    });
    expect(untrustedChannel.getInvidiousLink(server, null).pathSegments.last,
        untrustedChannel.authorId);
    expect(untrustedChannel.getYoutubeLink(null).pathSegments.last,
        untrustedChannel.authorId);
  });

  test('official YouTube and invalid server addresses cannot be shared', () {
    for (final address in [
      'https://youtube.com',
      'https://music.youtube.com',
      'https://youtu.be',
      'https://youtube.com.',
      'https://i.ytimg.com',
      'file:///tmp/instance',
      'not-a-server',
    ]) {
      expect(() => video.getInvidiousLink(Server(url: address), null),
          throwsFormatException);
    }
  });

  group('sharing sheet', () {
    const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
    late _ShareDb database;
    late _ShareApp app;
    late _SharePlayer player;
    late List<Map<Object?, Object?>> shared;
    late List<MethodCall> launched;
    Completer<String>? shareResult;

    setUp(() {
      database = _ShareDb(server);
      db = database;
      app = _ShareApp(server);
      player = _SharePlayer(video);
      shared = [];
      launched = [];
      shareResult = null;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(shareChannel, (call) async {
        shared.add(Map<Object?, Object?>.from(call.arguments as Map));
        return shareResult?.future ??
            'dev.fluttercommunity.plus/share/unavailable';
      });
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
        launched.add(call);
        return true;
      });
    });

    tearDown(() async {
      await app.close();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(shareChannel, null);
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'), null);
    });

    Future<AppLocalizations> open(WidgetTester tester,
        {ShareLinks item = video,
        bool timestamp = false,
        double textScale = 1,
        bool nested = false,
        bool inPlayer = false}) async {
      final action = Builder(builder: (context) {
        if (inPlayer) {
          return VideoShareButton(
              video: item as Video,
              showTimestampOption: timestamp,
              inPlayer: true);
        }
        return TextButton(
            onPressed: () =>
                showSharingSheet(context, item, showTimestampOption: timestamp),
            child: const Text('Open sharing'));
      });
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!),
          home: Scaffold(
              body: nested
                  ? Navigator(
                      onGenerateRoute: (_) =>
                          MaterialPageRoute<void>(builder: (_) => action))
                  : action),
        ),
      ));
      await tester
          .tap(inPlayer ? find.byIcon(Icons.share) : find.text('Open sharing'));
      await tester.pumpAndSettle();
      return AppLocalizations.of(tester.element(find.byType(BottomSheet)))!;
    }

    testWidgets(
        'configured sharing instance replaces the private host in the native share',
        (tester) async {
      database.sharingInstance = SettingsValue(
          sharingInstanceUrlSettingName, 'https://public.example:7443/view');
      final locals = await open(tester, timestamp: true);
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.text(locals.shareInvidiousLink));
      await tester.pumpAndSettle();
      expect(shared.single['text'],
          'https://public.example:7443/view/watch?v=dQw4w9WgXcQ&t=83');
      expect(database.selected, server);
      expect(launched, isEmpty);
    });

    testWidgets('offers Invidious first and a separate YouTube share choice',
        (tester) async {
      final locals = await open(tester);
      expect(find.text(locals.shareYoutubeLink), findsOneWidget);
      expect(find.text(locals.redirectInvidiousLink), findsNothing);
      expect(find.text(locals.shareInvidiousLink), findsOneWidget);
      expect(tester.getTopLeft(find.text(locals.shareInvidiousLink)).dy,
          lessThan(tester.getTopLeft(find.text(locals.shareYoutubeLink)).dy));
      await tester.tap(find.text(locals.shareInvidiousLink));
      await tester.pumpAndSettle();
      expect(shared.single, {
        'text': 'https://selected.example:8443/invidious/watch?v=dQw4w9WgXcQ'
      });
      expect(launched, isEmpty);
    });

    testWidgets('the player toolbar identifies its share action',
        (tester) async {
      final locals = await open(tester, inPlayer: true);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();
      expect(find.byTooltip(locals.share), findsOneWidget);
      expect(
          tester.getSemantics(find.byIcon(Icons.share)).tooltip, locals.share);
    });

    for (final youtube in [false, true]) {
      testWidgets(
          'a pending share ignores a replacement account returned by the lookup (YouTube $youtube)',
          (tester) async {
        database.lookup = Completer<Server>();
        final locals = await open(tester);
        await tester.tap(find.text(
            youtube ? locals.shareYoutubeLink : locals.shareInvidiousLink));
        await tester.pump();
        database.selected = server.copyWith(url: 'https://replacement.example');
        database.lookup!.complete(database.selected);
        await tester.pumpAndSettle();
        expect(shared, isEmpty);
      });
    }

    testWidgets(
        'Android Back dismisses the player share before player controls',
        (tester) async {
      var playerBackEvents = 0;
      bool playerBack(bool stop, RouteInfo info) {
        playerBackEvents++;
        return true;
      }

      BackButtonInterceptor.add(playerBack,
          zIndex: 2, ifNotYetIntercepted: true);
      addTearDown(() => BackButtonInterceptor.remove(playerBack));
      await open(tester, timestamp: true, inPlayer: true);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/navigation',
          const JSONMethodCodec()
              .encodeMethodCall(const MethodCall('popRoute')),
          (_) {});
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(playerBackEvents, 0);
      expect(shared, isEmpty);
    });

    for (final music in [false, true]) {
      for (final youtube in [false, true]) {
        for (final withTimestamp in [false, true]) {
          testWidgets(
              '${music ? 'Music' : 'Video'} shares ${youtube ? 'YouTube' : 'Invidious'} ${withTimestamp ? 'with' : 'without'} a timestamp',
              (tester) async {
            if (music) {
              database.sharingInstance = SettingsValue(
                  sharingInstanceUrlSettingName, 'https://public.example');
            }
            final item = music
                ? const MusicTrack(
                    videoId: 'dQw4w9WgXcQ',
                    title: 'Song',
                    artists: ['Artist']).toVideo()
                : video;
            final locals = await open(tester, item: item, timestamp: true);
            if (withTimestamp) {
              await tester.tap(find.byType(Checkbox));
              await tester.pump();
            }
            await tester.tap(find.text(
                youtube ? locals.shareYoutubeLink : locals.shareInvidiousLink));
            await tester.pumpAndSettle();
            final origin = youtube
                ? 'https://www.youtube.com'
                : music
                    ? 'https://public.example'
                    : 'https://selected.example:8443/invidious';
            expect(shared.single['text'],
                '$origin/watch?v=dQw4w9WgXcQ${withTimestamp ? '&t=83' : ''}');
            expect(launched, isEmpty);
          });
        }
      }
    }

    testWidgets('removing the timestamp applies to the YouTube share',
        (tester) async {
      final locals = await open(tester, timestamp: true);
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.text(locals.shareYoutubeLink));
      await tester.pumpAndSettle();
      expect(
          shared.single['text'], 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    });

    for (final youtube in [false, true]) {
      testWidgets(
          'alternate upload shares the original without a timestamp on '
          '${youtube ? 'YouTube' : 'Invidious'}', (tester) async {
        const alternate = Video(videoId: 'TW2IkSjGgjY');
        final playback =
            const MusicAlternateUpload(alternate).playbackFor(video);
        player.state = player.state.copyWith(currentlyPlaying: playback);
        final locals =
            await open(tester, item: playback, timestamp: true, inPlayer: true);
        expect(find.byType(Checkbox), findsNothing);
        await tester.tap(find.text(
            youtube ? locals.shareYoutubeLink : locals.shareInvidiousLink));
        await tester.pumpAndSettle();
        final link = Uri.parse(shared.single['text'] as String);
        expect(link.queryParameters, {'v': video.videoId});
      });
    }

    for (final pinned in [false, true]) {
      testWidgets(
          'edited download shares the original without a timestamp '
          '(pinned: $pinned)', (tester) async {
        const edited = DownloadedVideo(
          videoId: 'dQw4w9WgXcQ',
          title: 'Edited recording',
          lengthSeconds: 120,
          quality: '720p',
          sponsorEditSignature: 'edited',
        );
        player.state = player.state.copyWith(
          currentlyPlaying: pinned
              ? video.copyWith(
                  explicitMusicDownload: 'pinned', playbackSourceId: edited)
              : null,
          offlineCurrentlyPlaying: pinned ? null : edited,
        );
        final locals = await open(tester, timestamp: true, inPlayer: true);
        expect(find.byType(Checkbox), findsNothing);
        await tester.tap(find.text(
            pinned ? locals.shareYoutubeLink : locals.shareInvidiousLink));
        await tester.pumpAndSettle();
        expect(
          shared.single['text'],
          pinned
              ? 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'
              : 'https://selected.example:8443/invidious/watch?v=dQw4w9WgXcQ',
        );
      });
    }

    for (final youtube in [false, true]) {
      testWidgets(
          '${youtube ? 'YouTube' : 'Invidious'} timestamp retains the shared occurrence when the queue advances',
          (tester) async {
        final locals = await open(tester, timestamp: true);
        player.state = player.state.copyWith(
            currentlyPlaying: const Video(videoId: 'TW2IkSjGgjY'),
            position: const Duration(seconds: 5));
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
        await tester.tap(find.text(
            youtube ? locals.shareYoutubeLink : locals.shareInvidiousLink));
        await tester.pumpAndSettle();
        final link = Uri.parse(shared.single['text'] as String);
        expect(link.queryParameters, {'v': 'dQw4w9WgXcQ', 't': '83'});
      });
    }

    testWidgets('short landscape can scroll enlarged sharing controls',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(640, 240));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final locals = await open(tester, timestamp: true, textScale: 2);
      await tester.ensureVisible(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.ensureVisible(find.text(locals.shareYoutubeLink));
      await tester.pumpAndSettle();
      await tester.tap(find.text(locals.shareYoutubeLink));
      await tester.pumpAndSettle();
      expect(shared.single['text'],
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=83');
      expect(tester.takeException(), isNull);
    });

    for (final youtube in [false, true]) {
      for (final item in <ShareLinks>[
        channel,
        const PublicPlaylistShareLinks('PLshare_test')
      ]) {
        testWidgets(
            '${item is Channel ? 'channel' : 'playlist'} shares ${youtube ? 'YouTube' : 'Invidious'} without timestamp control',
            (tester) async {
          database.sharingInstance = SettingsValue(
              sharingInstanceUrlSettingName, 'https://public.example');
          final locals = await open(tester, item: item);
          expect(find.byType(Checkbox), findsNothing);
          await tester.tap(find.text(
              youtube ? locals.shareYoutubeLink : locals.shareInvidiousLink));
          await tester.pumpAndSettle();
          final link = Uri.parse(shared.single['text'] as String);
          expect(link.host, youtube ? 'www.youtube.com' : 'public.example');
          expect(link.queryParameters.containsKey('t'), isFalse);
          expect(launched, isEmpty);
        });
      }
    }

    testWidgets('onion instance is shared as text without launching a browser',
        (tester) async {
      database.selected = server.copyWith(url: 'http://selected.onion');
      app.setServer(database.selected);
      final locals = await open(tester);
      await tester.tap(find.text(locals.shareInvidiousLink));
      await tester.pumpAndSettle();
      expect(
          shared.single, {'text': 'http://selected.onion/watch?v=dQw4w9WgXcQ'});
      expect(launched, isEmpty);
    });

    testWidgets('a completed native share cannot dismiss a newer dialog',
        (tester) async {
      shareResult = Completer<String>();
      final locals = await open(tester);
      await tester.tap(find.text(locals.shareInvidiousLink));
      await tester.pump();
      expect(shared, hasLength(1));
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pump();
      unawaited(showDialog<void>(
          context: tester.element(find.text('Open sharing')),
          builder: (_) => const AlertDialog(title: Text('Keep dialog'))));
      shareResult!.complete('dev.fluttercommunity.plus/share/unavailable');
      await tester.pumpAndSettle();
      expect(find.text('Keep dialog'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final dispatched in [false, true]) {
      testWidgets(
          'a root dialog covers a nested share (already dispatched: $dispatched)',
          (tester) async {
        if (dispatched) {
          shareResult = Completer<String>();
        } else {
          database.lookup = Completer<Server>();
        }
        final locals = await open(tester, nested: true);
        final destination = find.text(locals.shareYoutubeLink);
        await tester.tap(destination);
        await tester.pump();
        expect(shared, hasLength(dispatched ? 1 : 0));
        unawaited(showDialog<void>(
            context: tester.element(destination),
            builder: (_) => const AlertDialog(title: Text('Root dialog'))));
        await tester.pumpAndSettle();
        if (dispatched) {
          shareResult!.complete('dev.fluttercommunity.plus/share/unavailable');
        } else {
          database.lookup!.complete(server);
        }
        await tester.pumpAndSettle();
        expect(shared, hasLength(dispatched ? 1 : 0));
        Navigator.pop(tester.element(find.text('Root dialog')));
        await tester.pumpAndSettle();
        expect(destination.hitTestable(), findsOneWidget);
        await tester.tap(destination);
        await tester.pumpAndSettle();
        expect(shared, hasLength(dispatched ? 2 : 1));
        expect(find.byType(BottomSheet), findsNothing);
      });
    }

    testWidgets('pending sharing disables both destinations and timestamp',
        (tester) async {
      database.lookup = Completer<Server>();
      final locals = await open(tester, timestamp: true);
      await tester.tap(find.text(locals.shareYoutubeLink));
      await tester.tap(find.text(locals.shareInvidiousLink));
      await tester.pump();
      for (final button
          in tester.widgetList<FilledButton>(find.byType(FilledButton))) {
        expect(button.onPressed, isNull);
      }
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
      database.lookup!.complete(server);
      await tester.pumpAndSettle();
      expect(shared, hasLength(1));
    });

    for (final youtube in [false, true]) {
      for (final change in ['profile', 'account', 'loading', 'dismissed']) {
        testWidgets(
            'pending ${youtube ? 'YouTube' : 'Invidious'} share stops after $change changes',
            (tester) async {
          database.lookup = Completer<Server>();
          final locals = await open(tester);
          await tester.tap(find.text(
              youtube ? locals.shareYoutubeLink : locals.shareInvidiousLink));
          await tester.pump();
          switch (change) {
            case 'profile':
              database.profileId = 'another-profile';
            case 'account':
              database.selected = server.copyWith(url: 'https://other.example');
            case 'loading':
              app.setGlobalLoading(true);
            case 'dismissed':
              Navigator.of(tester.element(find.byType(BottomSheet))).pop();
              await tester.pumpAndSettle();
          }
          database.lookup!.complete(server);
          await tester.pumpAndSettle();
          expect(shared, isEmpty);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}
