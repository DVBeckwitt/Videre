import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/views/components/music_recommendation_impression.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../test_app_cubit.dart';

const _server = Server(url: 'https://music.example', inUse: true);
const _domain = RecommendationDomain.music;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late ScrollController scroll;
  late bool current;

  setUp(() async {
    final lifecycle = binding.lifecycleState;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final detector = VisibilityDetectorController.instance;
    final interval = detector.updateInterval;
    detector.updateInterval = Duration.zero;
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(_server);
    app = TestAppCubit(AppState(0, _server, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    app.setServer(_server);
    scroll = ScrollController();
    current = true;
    addTearDown(() async {
      detector.updateInterval = interval;
      binding.handleAppLifecycleStateChanged(
          lifecycle ?? AppLifecycleState.resumed);
      scroll.dispose();
      RecommendationService.forProfile(db, db.profileId).dispose();
      await app.close();
      await db.close();
    });
  });

  RecommendationSnapshot snapshot() =>
      RecommendationSnapshot.tryParse(
          db.getSettings(recommendationSettingName(_domain))?.value,
          domain: _domain) ??
      const RecommendationSnapshot();

  Future<void> mount(WidgetTester tester,
          {bool active = true, int first = 1, double width = 100}) =>
      tester.pumpWidget(BlocProvider<AppCubit>.value(
          value: app,
          child: MaterialApp(
              home: TickerMode(
                  enabled: active,
                  child: Center(
                      child: SizedBox(
                          height: 100,
                          width: width,
                          child: SingleChildScrollView(
                              controller: scroll,
                              scrollDirection: Axis.horizontal,
                              child: Row(children: [
                                for (int id = first; id < first + 4; id++)
                                  MusicRecommendationImpression(
                                      track: MusicTrack(
                                          videoId: 'impression$id',
                                          title: 'Song $id',
                                          artists: const ['Artist'],
                                          isListed: true,
                                          durationSeconds: 150),
                                      isCurrent: () => current,
                                      child: const SizedBox.square(
                                          dimension: 100)),
                              ]))))))));

  Future<void> wait(WidgetTester tester, int ms) async {
    await tester.pump(Duration(milliseconds: ms));
    await RecommendationService.flushPending();
  }

  testWidgets('batches the half-visible cards after a second of active dwell',
      (tester) async {
    await mount(tester, active: false, width: 150);
    await wait(tester, 2000);
    expect(snapshot().musicImpressions, isEmpty);
    await mount(tester, width: 150);
    await wait(tester, 999);
    expect(snapshot().musicImpressions, isEmpty);
    await wait(tester, 100);
    expect(snapshot().musicImpressions.keys,
        unorderedEquals(['impression1', 'impression2']));
    expect(snapshot().revision, 1);
  });

  testWidgets('a short scroll past half a card restarts the entire dwell',
      (tester) async {
    // Exercise the normal throttled detector even when the user returns to the
    // same card before another visibility callback would have been delivered.
    VisibilityDetectorController.instance.updateInterval =
        const Duration(milliseconds: 500);
    await mount(tester);
    VisibilityDetectorController.instance.notifyNow();
    await wait(tester, 800);
    scroll.jumpTo(51);
    await tester.pump();
    scroll.jumpTo(0);
    await tester.pump();
    await wait(tester, 400);
    expect(snapshot().musicImpressions, isEmpty);
    await wait(tester, 700);
    expect(snapshot().musicImpressions.keys, ['impression1']);
  });

  testWidgets(
      'swapping the recording resets dwell and stale shelves cannot write',
      (tester) async {
    await mount(tester);
    await wait(tester, 900);
    await mount(tester, first: 2);
    await wait(tester, 200);
    expect(snapshot().musicImpressions, isEmpty);
    await wait(tester, 810);
    current = false;
    await wait(tester, 100);
    expect(snapshot().musicImpressions, isEmpty);
  });

  testWidgets('background time and a covering route interrupt dwell',
      (tester) async {
    await mount(tester);
    await wait(tester, 800);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await wait(tester, 1200);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await wait(tester, 800);
    expect(snapshot().musicImpressions, isEmpty);
    final context =
        tester.element(find.byType(MusicRecommendationImpression).first);
    showDialog<void>(
        context: context, builder: (_) => const Dialog(child: Text('Pause')));
    await tester.pumpAndSettle();
    await wait(tester, 1200);
    expect(snapshot().musicImpressions, isEmpty);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await wait(tester, 1200);
    expect(snapshot().musicImpressions.keys, ['impression1']);
  });

  testWidgets('history pause and a session change discard in-flight views',
      (tester) async {
    await mount(tester);
    await wait(tester, 1010);
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(true));
    await wait(tester, 1400);
    expect(snapshot().musicImpressions, isEmpty);
    await mount(tester, active: false);
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(false));
    await mount(tester);
    await wait(tester, 1010);
    RecommendationService.invalidateSession();
    await wait(tester, 100);
    expect(snapshot().musicImpressions, isEmpty);
  });
}
