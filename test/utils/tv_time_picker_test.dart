import 'package:clipious/utils/states/tv/time_picker.dart';
import 'package:clipious/utils/views/tv/components/tv_time_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('hour and minute deltas wrap independently across multiple periods',
      () async {
    final picker = TimePickerCubit('23:59:47');
    addTearDown(picker.close);
    picker.addHours(26);
    expect(picker.state, '01:59:47');
    picker.addMinutes(63);
    expect(picker.state, '01:02:47');
    picker.addHours(-51);
    picker.addMinutes(-124);
    expect(picker.state, '22:58:47');
  });

  testWidgets(
      'TV arrows wrap hours and minutes without carrying or losing seconds',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: TvTimePickerScreen(value: '23:59:47', onTimePicked: (_) {})));
    await tester.pumpAndSettle();
    final picker =
        tester.element(find.byType(TimeChanger).first).read<TimePickerCubit>();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(picker.state, '00:59:47');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(picker.state, '00:00:47');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(picker.state, '00:59:47');
    expect(displayTime(picker.state), '00:59');
  });
}
