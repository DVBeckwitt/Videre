import 'dart:async';

import 'package:clipious/app/services/android_incoming_links.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a notification during a failed read drains retained content', () async {
    const channel = MethodChannel('videre/incoming_links');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final reading = Completer<void>();
    final firstRead = Completer<List<Object?>>();
    var reads = 0;
    const link = (
      text: 'https://youtu.be/dQw4w9WgXcQ',
      share: false,
      audio: null,
    );
    final audio = Uri.parse('content://media/external/audio/media/1');
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'takePending');
      if (++reads == 1) {
        reading.complete();
        return firstRead.future;
      }
      return [
        {'text': link.text, 'share': link.share, 'initial': true},
        {'audioUri': audio.toString()},
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final batches = <List<AndroidIncomingContent>>[];
    final errors = <Object>[];
    final subscription = AndroidIncomingLinks.events().listen(
      batches.add,
      onError: errors.add,
    );
    addTearDown(subscription.cancel);
    await reading.future;

    final reply = await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('linksAvailable')),
      null,
    );
    expect(channel.codec.decodeEnvelope(reply!), isNull);
    firstRead.completeError(PlatformException(code: 'NO_ACTIVITY'));
    await Future<void>.delayed(Duration.zero);

    expect(errors.single, isA<PlatformException>());
    expect(reads, 2);
    expect(batches, [
      [link, (text: null, share: false, audio: audio)],
    ]);
  });
}
