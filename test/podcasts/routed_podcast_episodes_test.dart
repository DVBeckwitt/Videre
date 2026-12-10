import 'package:clipious/globals.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_feed_service.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/podcasts/services/podcast_progress_store.dart';
import 'package:clipious/podcasts/views/routed_podcast_episodes.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _VisibilitySettings extends Cubit<SettingsState>
    implements SettingsCubit {
  _VisibilitySettings() : super(SettingsState.init());

  void hideWatched(bool hide) => emit(state.copyWith(settings: {
        ...state.settings,
        hideWatchedSubscriptionsSettingName:
            SettingsValue(hideWatchedSubscriptionsSettingName, hide.toString()),
      }));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Publisher extends PodcastFeedService {
  String items = '';

  @override
  Future<PodcastFeed> fetch(String link) async => PodcastFeedParser.parse(
      '<rss><channel><title>Publisher</title>$items</channel></rss>',
      feedUrl: Uri.parse(link));
}

String _item(String name, String mime, [String? date]) => '''
  <item><guid>$name</guid><title>$name</title>
  ${date == null ? '' : '<pubDate>$date</pubDate>'}
  <enclosure url="https://publisher.example/$name" type="$mime"/>
  </item>''';

void main() {
  testWidgets(
      'watched filtering follows RSS video checkpoints and the live setting',
      (tester) async {
    await tester.runAsync(() async {
      db = await SembastSqfDb.createInMemory();
      final publisher = _Publisher()
        ..items = _item('movie', 'video/mp4') + _item('song', 'audio/mpeg');
      await PodcastLibraryService.forProfile(db, db.profileId,
              feedService: publisher)
          .subscribe('https://example.com/rss');
    });
    addTearDown(db.close);
    final settings = _VisibilitySettings()..hideWatched(true);
    addTearDown(settings.close);
    final library = PodcastLibraryService.forProfile(db, db.profileId);
    final videoId = library.episodesByMediaType(video: true).single.episode.id;
    final audioId = library.episodesByMediaType(video: false).single.episode.id;
    final store = PodcastProgressStore.forProfile(db, db.profileId);
    Future<void> checkpoint(String id, int seconds) async {
      await tester.runAsync(() => store.save(
          id,
          PodcastProgress(
              position: Duration(seconds: seconds),
              duration: const Duration(seconds: 100),
              completed: false)));
      await tester.pump();
    }

    await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
        value: settings,
        child: Directionality(
            textDirection: TextDirection.ltr,
            child: Column(children: [
              for (final video in [true, false])
                RoutedPodcastEpisodes(
                    video: video,
                    builder: (context, entries) => Text(
                        entries.map((entry) => entry.episode.title).join(',')))
            ]))));
    await checkpoint(videoId, 89);
    expect(find.text('movie'), findsOneWidget);
    await checkpoint(videoId, 90);
    expect(find.text('movie'), findsNothing);
    await checkpoint(audioId, 95);
    expect(find.text('song'), findsOneWidget);
    settings.hideWatched(false);
    await tester.pumpAndSettle();
    expect(find.text('movie'), findsOneWidget);
    settings.hideWatched(true);
    await tester.pumpAndSettle();
    expect(find.text('movie'), findsNothing);
    await checkpoint(videoId, 10);
    expect(find.text('movie'), findsOneWidget);
  });

  test(
      'cached routed episodes preserve chronology, publisher order and profile ownership',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final publisher = _Publisher();
    final owner = database.profileId;
    final first = PodcastLibraryService.forProfile(database, owner,
        feedService: publisher);
    final second = PodcastLibraryService.forProfile(
        database, (await database.createProfile('Second')).id);
    publisher.items = [
      _item('undated-a', 'audio/mpeg'),
      _item('older', 'audio/mpeg', '2024-01-01'),
      _item('watch', 'video/mp4'),
      _item('undated-b', 'audio/mpeg'),
      _item('newer', 'audio/mpeg', '2024-12-01'),
    ].join();
    final feed = await first.subscribe('https://publisher.example/rss');
    final cachedReader = PodcastLibraryService.forProfile(database, owner);
    final audio = cachedReader.episodesByMediaType(video: false);
    expect(audio.map((e) => e.episode.title),
        ['newer', 'older', 'undated-a', 'undated-b']);
    expect(
        audio.map((e) => (e.profileId, e.feed.id)).toSet(), {(owner, feed.id)});
    expect(cachedReader.episodesByMediaType(video: true).single.episode.title,
        'watch');
    expect(second.episodesByMediaType(video: true), isEmpty);
    publisher.items = _item('now-audio', 'audio/mp4');
    await first.refresh(feed.id);
    expect(cachedReader.episodesByMediaType(video: true), isEmpty);
    expect(cachedReader.episodesByMediaType(video: false).single.episode.title,
        'now-audio');
    await first.remove(feed.id);
    expect(cachedReader.episodesByMediaType(video: false), isEmpty);
  });
}
