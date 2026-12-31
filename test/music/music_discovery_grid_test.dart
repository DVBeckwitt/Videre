import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_discovery_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final grid = find.byType(MusicDiscoveryGrid);
  Finder card(int index) => find.byKey(ValueKey('card-$index'));
  final pages = <int>[];
  final taps = <int>[];
  final menus = <int>[];
  setUp(() {
    pages.clear();
    taps.clear();
    menus.clear();
  });

  Future<void> show(WidgetTester tester, int count,
      {Object source = 'all',
      int initialPage = 0,
      bool loading = false,
      double width = 390,
      double textScale = 1,
      TextDirection direction = TextDirection.ltr,
      PageController? outer}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 1100);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final body = SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: MusicDiscoveryGrid(
        source: source,
        initialPage: initialPage,
        itemCount: count,
        loading: loading,
        onPageChanged: pages.add,
        itemBuilder: (context, i) => MusicCatalogCard(
          key: ValueKey('card-$i'),
          compact: true,
          showPlayIndicator: true,
          title: 'Song $i with a long title',
          subtitle: 'Several artists and a producer',
          onOpen: () => taps.add(i),
          badge: IconButton(
            icon: const Icon(Icons.more_vert),
            onPressed: () => menus.add(i),
          ),
        ),
      ),
    );
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: outer == null
              ? body
              : PageView(
                  controller: outer,
                  children: [const SizedBox(), body, const SizedBox()],
                ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> swipe(WidgetTester tester, {bool right = false}) async {
    await tester.drag(grid, Offset(right ? 300 : -300, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('Linux fills the desktop and keeps the page on resize',
      (tester) async {
    await show(tester, 18, width: 1100);
    expect(tester.getTopLeft(card(5)).dy, tester.getTopLeft(card(0)).dy);
    expect(tester.getTopLeft(card(6)).dy,
        greaterThan(tester.getTopLeft(card(0)).dy));
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    expect(pages, [1]);
    tester.view.physicalSize = const Size(560, 1100);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(card(12)).dy,
        greaterThan(tester.getTopLeft(card(9)).dy));
    await tester.tap(card(17));
    expect(taps, [17]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('switching artists on the same page keeps that page interactive',
      (tester) async {
    await show(tester, 27, source: 'Jazz');
    await swipe(tester);
    expect(card(9), findsOneWidget);
    await show(tester, 27, source: 'Blues', initialPage: 1);
    expect(card(9), findsOneWidget);
    expect(card(0), findsNothing);
    await tester.tap(card(9));
    expect(taps, [9]);
    await show(tester, 5, source: 'Jazz', initialPage: 1);
    expect(card(0), findsOneWidget);
  });

  testWidgets('four swipes reach all 45 songs in three rows of three',
      (tester) async {
    final outer = PageController(initialPage: 1);
    addTearDown(outer.dispose);
    await show(tester, 45, outer: outer);
    await swipe(tester, right: true);
    for (var page = 0; page < 5; page++) {
      if (page != 0) await swipe(tester);
      final first = 9 * page;
      final origin = tester.getTopLeft(card(first));
      for (var slot = 0; slot < 9; slot++) {
        final point = tester.getTopLeft(card(first + slot));
        expect(point.dx, tester.getTopLeft(card(first + slot % 3)).dx);
        expect(point.dy, tester.getTopLeft(card(first + slot ~/ 3 * 3)).dy);
      }
      expect(tester.getTopLeft(card(first + 2)).dx, greaterThan(origin.dx));
      expect(tester.getTopLeft(card(first + 6)).dy, greaterThan(origin.dy));
    }
    await swipe(tester);
    expect(outer.page, 1);
    expect(pages, [1, 2, 3, 4]);
    await tester.tap(card(44));
    expect(taps, [44]);
  });

  testWidgets('only populated pages are reachable while songs arrive',
      (tester) async {
    final outer = PageController(initialPage: 1);
    addTearDown(outer.dispose);
    await show(tester, 1, loading: true, outer: outer);
    final initialHeight = tester.getSize(grid).height;
    expect(find.text('Finding music…'), findsOneWidget);
    expect(find.byTooltip('Next page'), findsNothing);
    await swipe(tester);
    expect(outer.page, 1);
    await show(tester, 9, loading: true, outer: outer);
    expect(tester.getSize(grid).height, greaterThan(initialHeight * 2));
    await swipe(tester);
    expect(pages, isEmpty);
    await show(tester, 10, loading: true, outer: outer);
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(pages, [1]);
    expect(card(9), findsOneWidget);
    expect(card(10), findsNothing);
    await show(tester, 22, outer: outer);
    expect(card(17), findsOneWidget);
    expect(find.text('Finding music…'), findsNothing);
    await tester.tap(find.byTooltip('Previous page'));
    await tester.pumpAndSettle();
    expect(pages, [1, 0]);
  });

  testWidgets('shrinking clamps the page and changing the source resets it',
      (tester) async {
    await show(tester, 28);
    await swipe(tester);
    await swipe(tester);
    await show(tester, 12);
    expect(pages, [1, 2, 1]);
    expect(card(9), findsOneWidget);
    await show(tester, 24, source: 'artist');
    expect(pages, [1, 2, 1, 0]);
    expect(card(0), findsOneWidget);
    await swipe(tester);
    expect(card(9), findsOneWidget);
    await show(tester, 2, source: 'artist');
    expect(pages.last, 0);
    expect(card(1), findsOneWidget);
  });

  testWidgets('narrow RTL cards keep the menu separate from play at large text',
      (tester) async {
    await show(tester, 12,
        width: 320, textScale: 2, direction: TextDirection.rtl);
    expect(tester.getTopLeft(card(0)).dx,
        greaterThan(tester.getTopLeft(card(1)).dx));
    final menu =
        find.descendant(of: card(0), matching: find.byType(IconButton));
    final play =
        find.descendant(of: card(0), matching: find.byType(CircleAvatar));
    expect(tester.getRect(menu).overlaps(tester.getRect(play)), isFalse);
    await tester.tap(menu);
    await tester.tap(play);
    expect(menus, [0]);
    expect(taps, [0]);
    await swipe(tester, right: true);
    expect(pages, [1]);
  });

  testWidgets('wide cards remain focusable without shifting a page',
      (tester) async {
    await show(tester, 27, width: 1440);
    expect(tester.getSize(card(0)).width, lessThan(220));
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    final origin = tester.getTopLeft(card(9));
    final title = find.text('Song 11 with a long title');
    Focus.of(tester.element(title), createDependency: false).requestFocus();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(card(9)), origin);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(taps, [11]);
  });
}
