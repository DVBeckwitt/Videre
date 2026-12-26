import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final tablet in [false, true]) {
    final device = tablet ? 'tablet' : 'phone';
    testWidgets(
        '$device loading keeps the thumbnail fixed while metadata scrolls',
        (tester) async {
      final size = tablet ? const Size(1020, 480) : const Size(360, 520);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: tablet
              ? const TabletVideoPlaceHolder()
              : const VideoPlaceHolder(),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(AnimatedPlaceHolder), findsOneWidget);
      expect(find.byType(Checkbox), findsOneWidget);
      final thumbnail = find.byType(ThumbnailPlaceHolder);
      final bounds = tester.getRect(thumbnail);
      expect(bounds.width, tablet ? 680 : 360);
      expect(bounds.height, bounds.width * 9 / 16);

      final panes = find.byType(SingleChildScrollView);
      expect(panes, findsNWidgets(tablet ? 2 : 1));
      final metadata = tester.getRect(panes.first);
      expect(metadata.top, greaterThan(bounds.bottom));
      final paragraph = find.byType(ParagraphPlaceHolder).first;
      final paragraphStart = tester.getTopLeft(paragraph);
      if (tablet) {
        expect(paragraphStart.dx, greaterThanOrEqualTo(bounds.right));
      }
      await tester.dragFrom(metadata.center, const Offset(0, -60));
      await tester.pump();
      expect(tester.getRect(thumbnail), bounds);
      final scroll =
          find.descendant(of: panes.first, matching: find.byType(Scrollable));
      expect(tester.state<ScrollableState>(scroll).position.pixels,
          greaterThan(0));
      if (tablet) {
        expect(tester.getTopLeft(paragraph), paragraphStart);
      } else {
        expect(tester.getTopLeft(paragraph).dy, lessThan(paragraphStart.dy));
      }
    });
  }
}
