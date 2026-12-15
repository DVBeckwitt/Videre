import 'package:clipious/player/services/watch_cast_sender.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
