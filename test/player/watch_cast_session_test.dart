import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/watch_cast_transport.dart';
import 'package:clipious/player/services/watch_cast_sender.dart';
import 'package:clipious/player/services/watch_cast_session.dart';
import 'package:clipious/player/services/watch_cast_source.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _NetworkTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _Player extends Fake implements PlayerCubit {
  @override
  final PlayerState state;
  @override
  WatchCastTransport? watchCastTransport;
  final controller = StreamController<PlayerState>.broadcast();
  final commands = <String>[];

  _Player(Video video)
      : state = PlayerState(
          currentlyPlaying: video,
          isHidden: false,
          isPlaying: true,
          position: const Duration(seconds: 12),
          playQueue: ListQueue<String>(),
        );

  @override
  bool get isClosed => controller.isClosed;
  @override
  Stream<PlayerState> get stream => controller.stream;
  @override
  int get playbackOccurrenceRevision => 1;
  @override
  int get backendPlaybackGeneration => 2;

  @override
  void play() => commands.add('play');
  @override
  void pause() => commands.add('pause');
  @override
  void seek(Duration position) =>
      commands.add('seek:${position.inMilliseconds}');
}

void main() {
  _NetworkTestBinding();
  const channel = MethodChannel('videre/watch_cast');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const peer = '127.0.0.1';

  late _Player player;
  late WatchCastSession session;
  int statusReads = 0;
  bool acceptLoad = false;
  bool disconnected = false;
  final sent = <String>[];

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((request) async {
      request.response.headers.contentType = ContentType('video', 'mp4');
      request.response.add([11]);
      await request.response.close();
    });
    final base = 'http://127.0.0.1:${origin.port}';
    final owner = BackendPlayback(Server(url: base));
    player = _Player(
      Video(
        videoId: 'fixture',
        title: 'Handoff fixture',
        backendPlayback: owner,
        formatStreams: [
          FormatStream(
            '$base/videoplayback',
            '18',
            'video/mp4',
            'medium',
            'mp4',
            null,
            null,
            null,
            null,
          ),
        ],
      ),
    );
    session = WatchCastSession();
    statusReads = 0;
    sent.clear();
    acceptLoad = false;
    disconnected = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call.method);
      switch (call.method) {
        case 'connection':
          return {'local': peer, 'remote': peer};
        case 'load':
          if (!acceptLoad) throw PlatformException(code: 'CAST_LOAD_FAILED');
          final arguments = call.arguments as Map;
          expect(arguments['time'], 12000);
          final receiver = HttpClient()..findProxy = (_) => 'DIRECT';
          try {
            final request = await receiver.getUrl(
              Uri.parse(arguments['url'] as String),
            );
            final response = await request.close();
            expect(response.statusCode, 200);
            expect(await response.expand((bytes) => bytes).toList(), [11]);
          } finally {
            receiver.close(force: true);
          }
          return null;
        case 'status':
          statusReads++;
          if (disconnected) return {'phase': 'lost', 'time': 0};
          final millis = statusReads < 3 ? 12000 + 250 * statusReads : 27000;
          if (statusReads < 2) expect(player.commands, isEmpty);
          return {'phase': 'playing', 'time': millis};
        default:
          return null;
      }
    });
    addTearDown(() async {
      await session.stop();
      session.dispose();
      await player.controller.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  });

  final receiver = const WatchCastReceiver(
    WatchCastKind.chromecast,
    'synthetic',
    'Local mocked Cast SDK',
  );

  test('failed handoff leaves existing local playback available', () async {
    await session.start(player, receiver);
    expect(session.active, isFalse);
    expect(session.failure, WatchCastFailure.unavailable);
    expect(player.commands, isEmpty);
    expect(sent.last, 'stop');
  });

  test(
    'handoff only pauses after progress and returns to reported receiver position',
    () async {
      acceptLoad = true;
      await session.start(player, receiver);
      expect(session.active, isTrue);
      expect(player.commands, ['pause']);
      await session.stop();
      expect(player.commands, ['pause', 'seek:27000', 'play']);
      expect(player.watchCastTransport, isNull);
    },
  );

  test(
    'receiver disconnect resumes at its last acknowledged position',
    () async {
      acceptLoad = true;
      await session.start(player, receiver);
      expect(session.position, const Duration(milliseconds: 12500));
      disconnected = true;
      final end = Stopwatch()..start();
      while (session.receiver != null &&
          end.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(session.failure, WatchCastFailure.connectionLost);
      expect(player.commands, ['pause', 'seek:12500', 'play']);
    },
  );
}
