import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/music/views/components/music_top_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (brightness, compact) in [
    for (final theme in Brightness.values)
      for (final phone in [true, false]) (theme, phone),
  ]) {
    testWidgets(
        'four chart source logos support touch and TV (${brightness.name}, compact: $compact)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 650);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var selected = MusicChartProvider.youtubeMusic;
      final choices = <MusicChartProvider>[];
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: StatefulBuilder(
          builder: (context, setState) => MusicTopChartHeader(
            compact: compact,
            provider: selected,
            market: 'United States',
            onChooseProvider: (source) => setState(() {
              selected = source;
              choices.add(source);
            }),
            onChooseChart: () {},
            onChooseGenre: (_) {},
            onOpenChart: () {},
          ),
        )),
      ));
      await tester.pumpAndSettle();

      Finder button(MusicChartProvider source) =>
          find.byKey(ValueKey('music-chart-source-${source.name}'));
      Finder logo(MusicChartProvider source) =>
          find.descendant(of: button(source), matching: find.byType(Image));
      expect(
          find.byKey(const ValueKey('music-home-choose-source')), findsNothing);
      final rowY = tester.getCenter(button(selected)).dy;
      for (final source in MusicChartProvider.values) {
        final name = musicChartProviderLabel(source);
        expect(find.text(name), findsNothing);
        expect(find.byTooltip(name), findsOneWidget);
        expect(logo(source), findsOneWidget);
        expect(tester.getCenter(button(source)).dy, rowY);
        final size = tester.getSize(button(source));
        expect(size.width, greaterThanOrEqualTo(kMinInteractiveDimension));
        expect(size.height, greaterThanOrEqualTo(kMinInteractiveDimension));
        final node = tester.getSemantics(logo(source));
        expect(node.label, name);
        expect(node.flagsCollection.isButton, isTrue);
        expect(node.flagsCollection.isSelected, source == selected);
      }
      expect(tester.takeException(), isNull);

      await tester.tap(button(MusicChartProvider.spotify));
      await tester.pumpAndSettle();
      Focus.of(tester.element(logo(MusicChartProvider.spotify))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(
          choices, [MusicChartProvider.spotify, MusicChartProvider.appleMusic]);
      expect(tester.getSemantics(logo(selected)).flagsCollection.isSelected,
          isTrue);
      expect(
          tester
              .getSemantics(logo(MusicChartProvider.spotify))
              .flagsCollection
              .isSelected,
          isFalse);
    });
  }
}
