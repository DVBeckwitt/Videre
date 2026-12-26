import 'dart:async';

import 'package:clipious/downloads/models/download_host_approval.dart';
import 'package:clipious/downloads/views/components/download_host_approval.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<BuildContext> _host(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(),
  ));
  return tester.element(find.byType(Scaffold));
}

void main() {
  final target = Uri.parse('https://media.example:8443/audio?token=private');

  for (final choice in [null, ...DownloadHostApproval.values]) {
    testWidgets('touch returns the selected download approval ($choice)',
        (tester) async {
      final context = await _host(tester);
      final locals = AppLocalizations.of(context)!;
      final result = showDownloadHostApproval(context, target);
      await tester.pumpAndSettle();

      expect(find.text(locals.downloadHostApprovalTitle), findsOneWidget);
      expect(
          find.text(
              locals.downloadHostApprovalMessage('https://media.example:8443')),
          findsOneWidget);
      expect(find.textContaining('token=private'), findsNothing);
      final label = switch (choice) {
        null => locals.cancel,
        DownloadHostApproval.once => locals.downloadHostAllowOnce,
        DownloadHostApproval.always => locals.downloadHostAlwaysAllow,
      };
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(await result, choice);
    });
  }

  testWidgets('Android Back dismisses the prompt without approving the host',
      (tester) async {
    final context = await _host(tester);
    final result = showDownloadHostApproval(context, target);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });

  testWidgets(
      'cancellation removes the pending dialog underneath a newer route',
      (tester) async {
    final context = await _host(tester);
    final cancelled = Completer<void>();
    final decisions = <DownloadHostApproval?>[];
    unawaited(
        showDownloadHostApproval(context, target, cancelled: cancelled.future)
            .then(decisions.add));
    await tester.pumpAndSettle();
    final navigator = Navigator.of(context);
    final newer = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Next page')));
    unawaited(navigator.push(newer));
    await tester.pumpAndSettle();

    cancelled.complete();
    await tester.pumpAndSettle();
    expect(decisions, [null]);
    expect(newer.isCurrent, isTrue);
    expect(find.text('Next page'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  for (final (size, forward) in [
    (const Size(800, 600), LogicalKeyboardKey.arrowRight),
    (const Size(320, 640), LogicalKeyboardKey.arrowDown),
  ]) {
    testWidgets(
        'TV remote starts on Cancel and can reach both approval actions at $size',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final context = await _host(tester);
      final locals = AppLocalizations.of(context)!;
      final result = showDownloadHostApproval(context, target);
      await tester.pumpAndSettle();

      bool focused(String label) =>
          Focus.of(tester.element(find.text(label))).hasFocus;
      expect(focused(locals.cancel), isTrue);
      await tester.sendKeyEvent(forward);
      await tester.pumpAndSettle();
      expect(focused(locals.downloadHostAllowOnce), isTrue);
      await tester.sendKeyEvent(forward);
      await tester.pumpAndSettle();
      expect(focused(locals.downloadHostAlwaysAllow), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(await result, DownloadHostApproval.always);
    });
  }
}
