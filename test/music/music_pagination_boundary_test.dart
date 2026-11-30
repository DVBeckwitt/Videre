import 'package:clipious/music/views/components/music_pagination_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('D-pad prefetch stays in its pane and keeps the row focused',
      (tester) async {
    final requests = <String>[];
    var manual = 0;
    Widget pane(String name) => Expanded(
          child: ListView(children: [
            TextButton(onPressed: () {}, child: Text('$name first')),
            const SizedBox(height: 220),
            TextButton(onPressed: () {}, child: Text('$name last')),
            MusicPaginationBoundary(
              onNearEnd: () => requests.add(name),
              child: TextButton(
                  onPressed: () => manual++, child: Text('$name more')),
            ),
          ]),
        );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: MusicPaginationScrollRegion(
              child: Row(children: [pane('Releases'), pane('Uploads')]))),
    ));
    final first = Focus.of(tester.element(find.text('Uploads first')));
    first.requestFocus();
    await tester.pumpAndSettle();
    expect(requests, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('Uploads last'))).hasPrimaryFocus,
        isTrue);
    expect(requests, ['Uploads']);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(manual, 1);
    expect(requests, ['Uploads']);
  });
}
