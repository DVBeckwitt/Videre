import 'package:clipious/main.dart' as app;
import 'package:clipious/music/views/components/music_song_hold.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FocusNode row;
  late FocusNode trailing;
  late bool previousTv;
  late List<String> actions;

  setUp(() {
    row = FocusNode();
    trailing = FocusNode();
    previousTv = app.isTv;
    app.isTv = true;
    actions = [];
  });

  tearDown(() {
    row.dispose();
    trailing.dispose();
    app.isTv = previousTv;
  });

  Future<void> pumpRow(WidgetTester tester,
      {bool selecting = false, String song = 'Song'}) async {
    void openActions() => actions.add('actions');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          },
          child: MusicSongHold(
            key: ValueKey(song),
            onHold: selecting ? null : openActions,
            child: ListTile(
              focusNode: row,
              title: Text(song),
              onTap: () => actions.add(selecting ? 'select' : 'play'),
              onLongPress: selecting ? null : openActions,
              trailing: IconButton(
                focusNode: trailing,
                onPressed: () => actions.add('trailing'),
                icon: const Icon(Icons.more_vert),
              ),
            ),
          ),
        ),
      ),
    ));
    row.requestFocus();
    await tester.pumpAndSettle();
  }

  testWidgets('TV short Select plays and held Select opens actions once',
      (tester) async {
    await pumpRow(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(actions, ['play']);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    expect(actions, ['play']);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    expect(actions, ['play', 'actions']);
  });

  testWidgets('moving focus cancels the hold and preserves trailing controls',
      (tester) async {
    await pumpRow(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    trailing.requestFocus();
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    expect(actions, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(actions, ['trailing']);
    row.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(actions, ['trailing', 'play']);
  });

  testWidgets('selection mode delegates to its normal activation',
      (tester) async {
    await pumpRow(tester, selecting: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(actions, ['select']);
  });

  testWidgets('replacing a focused song cancels its pending Select',
      (tester) async {
    await pumpRow(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await pumpRow(tester, song: 'New song');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    expect(actions, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(actions, ['play']);
  });

  testWidgets('phone rows retain touch and ordinary keyboard activation',
      (tester) async {
    app.isTv = false;
    await pumpRow(tester);
    await tester.longPress(find.text('Song'));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(actions, ['actions', 'play']);
  });
}
