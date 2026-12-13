import 'dart:async';

import 'package:clipious/app/views/components/startup_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a quick headless open needs no frame or temporary app',
      (tester) async {
    final views = <Widget>[];
    await openStartupStorage(() async {}, show: views.add);
    await tester.pump(const Duration(seconds: 1));
    expect(views, isEmpty);
  });

  testWidgets('slow storage draws a frame without starting account work',
      (tester) async {
    final release = Completer<void>();
    final views = <Widget>[];
    var ready = false;
    final opening = openStartupStorage(() => release.future, show: views.add)
        .then((_) => ready = true);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(views.single);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(ready, isFalse);
    release.complete();
    await opening;
    expect(ready, isTrue);
  });

  testWidgets('retry cannot start a second concurrent storage open',
      (tester) async {
    final views = <Widget>[];
    final release = Completer<void>();
    var attempts = 0;
    final opening = openStartupStorage(() async {
      if (++attempts == 1) throw TimeoutException('private diagnostic');
      await release.future;
    }, show: views.add);
    await tester.idle();
    await tester.pumpWidget(views.single);
    await tester.pumpAndSettle();
    expect(find.textContaining('private diagnostic'), findsNothing);
    final retry = find.text('Retry');
    await tester.tap(retry);
    await tester.tap(retry);
    await tester.pumpWidget(views.last);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(attempts, 2);
    expect(views, hasLength(2));
    release.complete();
    await opening;
  });
}
