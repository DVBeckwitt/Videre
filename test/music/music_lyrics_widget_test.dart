import 'dart:async';

import 'package:clipious/music/models/music_current_cue.dart';
import 'package:clipious/music/models/music_lyrics.dart';
import 'package:clipious/music/services/local_music_timed_lyrics.dart';
import 'package:clipious/music/services/music_lyrics_widget.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountedMetadata extends MusicCueTimeline {
  _CountedMetadata(super.cues);
  int reads = 0;

  @override
  MusicLyricCueMetadata? operator [](Object? key) {
    reads++;
    return super[key];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('videre/music_lyrics_widget');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const first = (positionMs: 1000, text: 'First line', active: true);
  const second = (positionMs: 2500, text: 'Second line', active: true);
  late MusicLyricsWidget widget;
  late MusicLyricsWidgetPlayback? playback;
  late List<Map<Object?, Object?>?> updates;
  late List<Duration> requestedSeeks;
  late bool Function() canExecuteSeek;

  MusicLyricsWidgetPlayback song({
    String profile = 'profile-one',
    String occurrence = 'queue-one',
    int timeline = 1,
    List<MusicLyricsWidgetRow> rows = const [first],
  }) =>
      (
        owner: (profile, occurrence),
        timeline: timeline,
        title: 'Same title',
        rows: rows,
      );

  Future<bool> tap(Object? token, Object? positionMs) async {
    final reply = Completer<bool>();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('seek', {'token': token, 'positionMs': positionMs}),
      ),
      (data) => reply.complete(channel.codec.decodeEnvelope(data!) as bool),
    );
    return reply.future;
  }

  setUp(() {
    playback = null;
    updates = [];
    requestedSeeks = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setLyrics');
      updates.add(call.arguments as Map<Object?, Object?>?);
      return null;
    });
    widget = MusicLyricsWidget(
      readPlayback: () => playback,
      seek: (position, isCurrent) {
        requestedSeeks.add(position);
        canExecuteSeek = isCurrent;
        return true;
      },
      updates: const [],
    );
  });

  tearDown(() async {
    await widget.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('shows a bounded window and seeks using the adjusted cue times', () {
    const cues = [
      (start: Duration.zero, text: 'Opening'),
      (start: Duration(seconds: 1), text: 'First line'),
      (start: Duration(seconds: 2), text: 'Second line'),
      (start: Duration(seconds: 3), text: 'Third line'),
      (start: Duration(seconds: 4), text: 'Last line'),
    ];
    final rows = musicLyricsWidgetRows(
      cues,
      anchor: 2,
      active: true,
      delay: const Duration(milliseconds: 500),
      seekLimit: const Duration(milliseconds: 2600),
    );
    expect(rows, [
      (positionMs: 1500, text: 'First line', active: false),
      (positionMs: 2500, text: 'Second line', active: true),
    ]);
    final beforeFirstCue = musicLyricsWidgetRows(
      cues,
      anchor: -1,
      active: false,
      delay: const Duration(milliseconds: -500),
      seekLimit: const Duration(seconds: 3),
    );
    expect(
        beforeFirstCue.first, (positionMs: 0, text: 'Opening', active: false));
    expect(beforeFirstCue, hasLength(3));
  });

  test('uses the shared cue anchor without highlighting a silent break', () {
    const lyrics = MusicLyrics.synced(
      [
        (start: Duration(milliseconds: 150), text: 'Opening'),
        (start: Duration(milliseconds: 800), text: 'Next line'),
      ],
      breakStarts: [Duration(milliseconds: 400)],
    );
    const delay = Duration(milliseconds: 25);
    final beforeBreak =
        currentMusicCueAt(lyrics, const Duration(milliseconds: 424), delay);
    final inBreak =
        currentMusicCueAt(lyrics, const Duration(milliseconds: 425), delay)!;
    expect(beforeBreak, (index: 0, text: 'Opening'));
    expect(inBreak, (index: 0, text: null));
    expect(
      musicLyricsWidgetRows(
        lyrics.cues,
        anchor: inBreak.index,
        active: inBreak.text != null,
        delay: delay,
        seekLimit: const Duration(seconds: 1),
      ),
      [
        (positionMs: 175, text: 'Opening', active: false),
        (positionMs: 825, text: 'Next line', active: false),
      ],
    );
  });

  test('an overlapping subtitle resumes until its exclusive end', () {
    const lyrics = MusicLyrics.synced([
      (start: Duration(seconds: 1), text: 'Longer part'),
      (start: Duration(seconds: 2), text: 'Shorter part'),
    ], metadataByCue: {
      0: MusicLyricCueMetadata(end: Duration(seconds: 5)),
      1: MusicLyricCueMetadata(end: Duration(seconds: 3)),
    });
    MusicCurrentCue? at(int second) =>
        currentMusicCueAt(lyrics, Duration(seconds: second), Duration.zero);
    expect(at(2), (index: 1, text: 'Shorter part'));
    expect(at(3), (index: 0, text: 'Longer part'));
    expect(at(5), (index: 1, text: null));
  });

  test('changing an explicit end on a caller-owned map invalidates a gap', () {
    final metadata = {
      0: const MusicLyricCueMetadata(end: Duration(seconds: 1)),
      1: const MusicLyricCueMetadata(end: Duration(seconds: 3)),
    };
    final song = MusicLyrics.synced(const [
      (start: Duration.zero, text: 'A'),
      (start: Duration(seconds: 2), text: 'B'),
    ], metadataByCue: metadata);
    MusicCurrentCue? atGap() =>
        currentMusicCueAt(song, const Duration(seconds: 4), Duration.zero);
    expect(atGap(), (index: 1, text: null));
    metadata[0] = const MusicLyricCueMetadata(end: Duration(seconds: 6));
    expect(atGap(), (index: 0, text: 'A'));
  });

  for (final sustained in [false, true]) {
    test('backward scrubbing skips expired cues with sustained line=$sustained',
        () {
      const count = 4096;
      final metadata = _CountedMetadata([
        for (var i = 0; i < count; i++)
          MusicLyricCueMetadata(
              end: sustained && i == 0
                  ? const Duration(seconds: count)
                  : Duration(milliseconds: i * 1000 + 500)),
      ]);
      final song = MusicLyrics.synced([
        for (var i = 0; i < count; i++)
          (start: Duration(seconds: i), text: 'Cue $i'),
      ], metadataByCue: metadata);
      for (var i = count - 1; i >= count ~/ 2; i--) {
        final gap = Duration(milliseconds: i * 1000 + 500);
        expect(currentMusicCueAt(song, gap, Duration.zero),
            sustained ? (index: 0, text: 'Cue 0') : (index: i, text: null));
      }
      expect(metadata.reads, lessThanOrEqualTo(count * 2));
    });
  }

  test('timed sidecars resume simultaneous vocals in source order', () {
    final song = decodeLocalTimedLyrics([
      {'startMs': 0, 'endMs': 4000, 'text': 'A'},
      {'startMs': 0, 'endMs': 5000, 'text': 'B'},
      {'startMs': 1000, 'endMs': 2000, 'text': 'C'},
    ], source: 'test')!;
    expect(song.metadataByCue, isA<MusicCueTimeline>());
    MusicCurrentCue? at(int t) =>
        currentMusicCueAt(song, Duration(seconds: t), Duration.zero);
    expect(at(2), (index: 0, text: 'A'));
    expect(at(4), (index: 1, text: 'B'));
    expect(at(5), (index: 2, text: null));
  });

  test('scrubbing respects simultaneous ends, breaks and changed track timing',
      () {
    const cues = [
      (start: Duration.zero, text: 'Cue A'),
      (start: Duration.zero, text: 'Cue B'),
      (start: Duration(seconds: 2), text: 'Cue C'),
      (start: Duration(seconds: 3), text: 'Cue D'),
    ];
    MusicLyrics track(int secondEnd) => MusicLyrics.synced(cues,
        metadataByCue: MusicCueTimeline([
          const MusicLyricCueMetadata(end: Duration(seconds: 1)),
          MusicLyricCueMetadata(end: Duration(seconds: secondEnd)),
          const MusicLyricCueMetadata(end: Duration(seconds: 3)),
          const MusicLyricCueMetadata(end: Duration(seconds: 4)),
        ]),
        breakStarts: const [Duration(seconds: 6)]);
    final short = track(4);
    final long = track(7);
    MusicCurrentCue? at(MusicLyrics song, int second) =>
        currentMusicCueAt(song, Duration(seconds: second), Duration.zero);
    expect(at(short, 4), (index: 3, text: null));
    expect(at(long, 6), (index: 3, text: null));
    expect(at(long, 4), (index: 1, text: 'Cue B'));
    expect(at(long, 3), (index: 3, text: 'Cue D'));
    expect(at(long, 0), (index: 0, text: 'Cue A'));
    expect(at(short, 4), (index: 3, text: null));
  });

  test('updates only on cue changes and seeks the line originally displayed',
      () async {
    playback = song();
    widget.refresh();
    playback = song(rows: [first]);
    widget.refresh();
    final original = updates.single!;
    final token = original['token'];
    expect(original['cues'], [
      {'positionMs': 1000, 'text': 'First line', 'active': true},
    ]);

    playback = song(rows: [second]);
    widget.refresh();
    expect(updates, hasLength(2));
    expect(updates.last!['token'], token);
    expect(await tap(token, 1000), isTrue);
    expect(await tap(token, 2500), isTrue);
    expect(await tap(token, 1001), isFalse);
    expect(await tap(token, '1000'), isFalse);
    expect(requestedSeeks, [
      const Duration(seconds: 1),
      const Duration(milliseconds: 2500),
    ]);
  });

  test('rejects a delayed tap and queued seek after the occurrence changes',
      () async {
    playback = song();
    widget.refresh();
    final token = updates.last!['token'];
    expect(await tap(token, 1000), isTrue);
    expect(canExecuteSeek(), isTrue);

    playback = song(occurrence: 'queue-two');
    expect(canExecuteSeek(), isFalse);
    expect(await tap(token, 1000), isFalse);
    widget.refresh();
    expect(updates.last!['token'], isNot(token));
    expect(await tap(token, 1000), isFalse);
    expect(await tap(updates.last!['token'], 1000), isTrue);
  });

  test('withdraws the snapshot during a profile transition', () async {
    playback = song();
    widget.refresh();
    final token = updates.last!['token'];
    expect(await tap(token, 1000), isTrue);
    playback = null;
    expect(canExecuteSeek(), isFalse);
    expect(await tap(token, 1000), isFalse);
    widget.refresh();
    expect(updates.last, isNull);

    playback = song(profile: 'profile-two');
    widget.refresh();
    expect(updates.last!['token'], isNot(token));
    expect(await tap(token, 1000), isFalse);
  });

  test('invalidates taps and queued seeks when the lyric timing is edited',
      () async {
    playback = song();
    widget.refresh();
    final token = updates.last!['token'];
    expect(await tap(token, 1000), isTrue);

    playback = song(timeline: 2, rows: const [second]);
    expect(canExecuteSeek(), isFalse);
    expect(await tap(token, 1000), isFalse);
    widget.refresh();
    expect(updates.last!['token'], isNot(token));
    expect(await tap(updates.last!['token'], 1000), isFalse);
    expect(await tap(updates.last!['token'], 2500), isTrue);
  });
}
