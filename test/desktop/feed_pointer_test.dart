import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_song_hold.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);
  const video = Video(
    videoId: 'feed-video',
    title: 'Video',
    author: 'Channel',
    lengthSeconds: 200,
  );
  final actions = <String>[];
  setUp(() async {
    actions.clear();
    db = await SembastSqfDb.createInMemory();
  });
  tearDown(() => db.close());

  Future<void> show(WidgetTester tester, Widget item) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SizedBox(width: 320, child: item)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> rightClick(WidgetTester tester, Finder item) async {
    await tester.tap(item,
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
  }

  Future<void> checkPointer(WidgetTester tester, String label) async {
    final item = find.text(label);
    final mouse =
        await tester.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
    await mouse.addPointer(location: tester.getCenter(item));
    await tester.pumpAndSettle();
    expect(tester.binding.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.click);
    await mouse.removePointer();
    await rightClick(tester, item);
    expect(actions, ['menu']);
    await tester.tap(item, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(actions, ['menu', 'play']);
  }

  Widget card(VideoCardLayout layout,
          {Video entry = video, bool menu = true}) =>
      VideoListItem(
        video: entry,
        layout: layout,
        allowModalSheet: menu,
        openVideoOverride: (_, __) => actions.add('play'),
        showVideoModalSheet: (_, __) => actions.add('menu'),
      );

  for (final layout in VideoCardLayout.values) {
    testWidgets('right-click opens only the menu for $layout', (tester) async {
      await show(tester, card(layout));
      await checkPointer(tester, 'Video');
    }, variant: linux);
  }

  testWidgets('disabled and filtered video menus stay closed', (tester) async {
    for (final layout in [VideoCardLayout.flowFeed, VideoCardLayout.flowRow]) {
      await show(tester, card(layout, menu: false));
      await rightClick(tester, find.text('Video'));
      await show(tester, card(layout, entry: video.copyWith(filtered: true)));
      await rightClick(tester, find.byType(VideoListItem));
    }
    expect(actions, isEmpty);
  }, variant: linux);

  Widget song({bool selecting = false}) {
    final menu = selecting ? null : () => actions.add('menu');
    return MusicSongHold(
      onHold: menu,
      child: ListTile(
        title: const Text('Song'),
        onTap: () => actions.add(selecting ? 'select' : 'play'),
        onLongPress: menu,
        trailing: IconButton(
            onPressed: () => actions.add('trailing'),
            icon: const Icon(Icons.more_vert)),
      ),
    );
  }

  testWidgets('song actions preserve click, keyboard and trailing controls',
      (tester) async {
    await show(tester, song());
    await checkPointer(tester, 'Song');
    await tester.tap(find.byIcon(Icons.more_vert),
        kind: PointerDeviceKind.mouse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(actions, ['menu', 'play', 'trailing', 'play']);
  }, variant: linux);

  testWidgets('catalog cards share song actions', (tester) async {
    await show(
        tester,
        MusicCatalogCard(
          title: 'Song',
          onOpen: () => actions.add('play'),
          onLongPress: () => actions.add('menu'),
        ));
    await checkPointer(tester, 'Song');
  }, variant: linux);

  testWidgets('selection does not expose a song menu', (tester) async {
    await show(tester, song(selecting: true));
    await rightClick(tester, find.text('Song'));
    await tester.tap(find.text('Song'), kind: PointerDeviceKind.mouse);
    expect(actions, ['select']);
  }, variant: linux);

  testWidgets('phone menus still require long press', (tester) async {
    await show(tester, song());
    await rightClick(tester, find.text('Song'));
    await tester.longPress(find.text('Song'));
    await show(tester, card(VideoCardLayout.flowFeed));
    await rightClick(tester, find.text('Video'));
    await tester.longPress(find.text('Video'));
    expect(actions, ['menu', 'menu']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
