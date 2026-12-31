import 'dart:async';

import 'package:clipious/desktop/desktop_periodic_task.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('reconciliation keeps the deadline and slow polls never overlap',
      (tester) async {
    final task = DesktopPeriodicTask('refresh');
    final first = Completer<void>();
    const interval = Duration(hours: 1);
    var checks = 0;
    void reconcile() => task.start(
        owner: 'profile',
        interval: interval,
        run: (_) async {
          checks++;
          if (checks == 1) await first.future;
        });
    reconcile();
    await tester.pump(interval);
    expect(checks, 1);
    first.complete();
    await tester.pump(const Duration(minutes: 30));
    reconcile();
    expect(checks, 1);
    await tester.pump(const Duration(minutes: 30));
    expect(checks, 2);
    task.stop();
    await tester.pump(interval);
    expect(checks, 2);
  });

  testWidgets('changing owner, interval or disabling invalidates a live poll',
      (tester) async {
    final task = DesktopPeriodicTask('refresh');
    final polls = <bool Function()>[];
    void start(String profile, int hours) => task.start(
        owner: profile,
        interval: Duration(hours: hours),
        run: (current) async => polls.add(current));
    start('first', 1);
    start('first', 2);
    start('second', 2);
    expect(polls.map((poll) => poll()), [false, false, true]);
    task.stop();
    expect(polls.last(), isFalse);
  });

  testWidgets('network failure leaves the next refresh scheduled',
      (tester) async {
    final task = DesktopPeriodicTask('refresh');
    const interval = Duration(minutes: 15);
    var checks = 0;
    task.start(
        owner: 'profile',
        interval: interval,
        run: (_) async {
          if (++checks == 1) throw StateError('offline');
        });
    await tester.pump();
    await tester.pump(interval);
    expect(checks, 2);
    task.stop();
  });
}
