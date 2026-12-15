import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/services/watch_cast_sender.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/watch_output_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _OutputPickerPlayer extends Fake implements PlayerCubit {
  @override
  Duration get duration => const Duration(minutes: 1);
}

void main() {
  test('Chromecast sends transport commands and retains receiver position',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('videre/watch_cast');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'connection' => {'local': '192.168.1.4', 'remote': '192.168.1.5'},
        'status' => {'phase': 'playing', 'time': 6017},
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final sender = await ChromeWatchCastSender.connect(
        const WatchCastReceiver(WatchCastKind.chromecast, 'living', 'Fixture'));
    expect(sender.peerAddress.address, '192.168.1.5');
    await sender.load(Uri.parse('http://192.168.1.4/session/source.mp4'),
        'video/mp4', 'Fixture', const Duration(milliseconds: 1250));
    expect(await sender.status(), (
      phase: WatchCastPhase.playing,
      position: const Duration(milliseconds: 6017),
    ));
    await sender.seek(const Duration(milliseconds: 20122));
    await sender.pause();
    await sender.play();
    await sender.close();
    expect(calls.map((entry) => entry.method), [
      'select',
      'connection',
      'load',
      'status',
      'seek',
      'pause',
      'play',
      'stop',
    ]);
    expect(calls[2].arguments, {
      'url': 'http://192.168.1.4/session/source.mp4',
      'mime': 'video/mp4',
      'title': 'Fixture',
      'time': 1250,
    });
    expect(calls[4].arguments, {'time': 20122});
  });
  for (final (width, scale) in [(320.0, 2.0), (720.0, 1.0)]) {
    testWidgets(
        'discovery preserves manual FCast touch target at $width/$scale',
        (tester) async {
      tester.view.physicalSize = Size(width, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const channel = MethodChannel('videre/watch_cast');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var found = <Map<String, Object>>[];
      final selections = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'select') {
          selections.add((call.arguments as Map)['id'] as String);
        }
        return call.method == 'receivers' ? found : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final player = _OutputPickerPlayer();
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showWatchOutputPicker(
                context,
                player,
                openVidereTv: () async {},
                disconnectVidereTv: () async {},
                videreConnected: false,
              ),
              child: const Text('Open picker'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Open picker'));
      await tester.pumpAndSettle();
      final manual = find.byKey(const ValueKey('watch-fcast-manual'));
      expect(manual.hitTestable(), findsOneWidget);
      final manualRect = tester.getRect(manual);
      final gesture = await tester.startGesture(manualRect.center);
      found = [
        {'type': 'chromecast', 'id': 'fixed-a', 'name': 'Test device A'},
      ];
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      final device = find.byKey(
          const ValueKey<(WatchCastKind, String, String?, int?)>(
              (WatchCastKind.chromecast, 'fixed-a', null, null)));
      expect(tester.getRect(manual), manualRect);
      final original = tester.getRect(device);

      found = [
        {'type': 'chromecast', 'id': 'new-first', 'name': 'Test device B'},
        {'type': 'chromecast', 'id': 'fixed-a', 'name': 'Test device A'},
      ];
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(tester.getRect(device), original);
      expect(tester.getRect(manual), manualRect);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(selections, isEmpty);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }
}
