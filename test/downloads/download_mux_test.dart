import 'dart:io';

import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/services/download_mux.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const download = DownloadedVideo(
    videoId: 'id',
    title: 'Video title',
    author: 'Channel',
    lengthSeconds: 123,
    quality: 'audio',
    audioOnly: true,
  );

  test('chapter ranges use millisecond offsets and escape metadata text', () {
    const chapters = [
      VideoChapter(title: 'Fin', start: Duration(milliseconds: 2375)),
      VideoChapter(
          title: 'Intro = #1; C:\\source\r\n[CHAPTER]\x00',
          start: Duration.zero),
      VideoChapter(title: 'Duplicate', start: Duration(milliseconds: 2375)),
      VideoChapter(title: 'Blank end', start: Duration(seconds: 5)),
      VideoChapter(title: 'Negative', start: Duration(microseconds: -1)),
      VideoChapter(title: ' \x00 ', start: Duration(seconds: 1)),
    ];
    expect(
        videoChapterMetadata(chapters, const Duration(seconds: 5)),
        [
          ';FFMETADATA1',
          '[CHAPTER]',
          'TIMEBASE=1/1000',
          'START=0',
          'END=2375',
          r'title=Intro \= \#1\; C:\\source' '\\',
          '[CHAPTER]',
          '[CHAPTER]',
          'TIMEBASE=1/1000',
          'START=2375',
          'END=5000',
          'title=Fin',
          '',
        ].join('\n'));
    expect(videoChapterMetadata(chapters, Duration.zero), isEmpty);
    expect(videoChapterMetadata([], const Duration(seconds: 5)), isEmpty);
  });

  test('chapter mux maps media, chapters and optional captions independently',
      () {
    for (final container in DownloadContainer.values) {
      for (final withCaptions in [false, true]) {
        final args = videoDownloadMuxArguments(
          videoPath: 'video.part',
          audioPath: 'audio.part',
          output: 'out.${container.name}',
          container: container,
          chapterPath: 'chapters.ffmetadata',
          caption: withCaptions ? Caption('English', 'eng', '') : null,
          captionPath: withCaptions ? 'caption.vtt' : null,
        );
        expect(args, [
          '-y',
          '-i',
          'video.part',
          '-i',
          'audio.part',
          if (withCaptions) ...['-i', 'caption.vtt'],
          '-f',
          'ffmetadata',
          '-i',
          'chapters.ffmetadata',
          '-map',
          '0:v:0',
          '-map',
          '1:a:0',
          if (withCaptions) ...[
            '-map',
            '2:s:0',
            '-c:s',
            container == DownloadContainer.mp4 ? 'mov_text' : 'webvtt',
            '-metadata:s:s:0',
            'title=English',
            '-metadata:s:s:0',
            'language=eng',
          ],
          '-map_chapters',
          withCaptions ? '3' : '2',
          '-c:v',
          'copy',
          '-c:a',
          'copy',
          'out.${container.name}',
        ]);
      }
    }
    final withoutChapters = videoDownloadMuxArguments(
      videoPath: 'video.part',
      audioPath: 'audio.part',
      output: 'out.mp4',
      container: DownloadContainer.mp4,
      caption: Caption('English', null, ''),
      captionPath: 'caption.vtt',
    );
    expect(withoutChapters, isNot(contains('ffmetadata')));
    expect(withoutChapters, isNot(contains('-map_chapters')));
    expect(withoutChapters, containsAllInOrder(['2:s:0', 'mov_text']));
  });

  test('WebM Opus exports copy audio into Ogg with only the selected song tags',
      () {
    final args = musicMuxArguments(
      input: '/tmp/source.webm',
      output: '/tmp/export.ogg',
      sourceCodec: 'Opus',
      video: download.copyWith(
        container: DownloadContainer.webm,
        musicFormat: MusicDownloadFormat.opus,
        musicMetadata: const MusicMetadata(
          title: ' One = "Song" ',
          artist: ' Musicien ',
          album: 'Album\x00',
        ),
      ),
    );
    expect(args, [
      '-y',
      '-protocol_whitelist',
      'file',
      '-f',
      'matroska',
      '-i',
      '/tmp/source.webm',
      '-map',
      '0:a:0',
      '-c:a',
      'copy',
      '-map_metadata',
      '-1',
      '-map_metadata:s',
      '-1',
      '-map_chapters',
      '-1',
      '-metadata',
      'title=One = "Song"',
      '-metadata',
      'artist=Musicien',
      '-metadata',
      'album=Album',
      '-f',
      'opus',
      '/tmp/export.ogg',
    ]);
  });

  test('AAC uses M4A tags and falls back to available video labels', () {
    final args = musicMuxArguments(
      input: '/tmp/source.m4a',
      output: '/tmp/export.m4a',
      video: download.copyWith(
        container: DownloadContainer.mp4,
        musicFormat: MusicDownloadFormat.m4a,
        musicMetadata: const MusicMetadata(title: ' ', artist: '', album: ' '),
      ),
    );
    expect(args, containsAllInOrder(['-f', 'mov', '-i', '/tmp/source.m4a']));
    expect(
        args,
        containsAllInOrder([
          '-c:a',
          'copy',
          'title=Video title',
          'artist=Channel',
          '-f',
          'ipod',
          '/tmp/export.m4a'
        ]));
    expect(args.any((arg) => arg.startsWith('album=')), isFalse);
  });

  test('default MP3 transcodes the source to highest quality LAME VBR', () {
    final args = musicMuxArguments(
      input: '/tmp/source.webm',
      output: '/tmp/song.mp3',
      video: download,
      sourceCodec: 'opus',
    );
    expect(args,
        containsAllInOrder(['-c:a', 'libmp3lame', '-q:a', '0', '-f', 'mp3']));
  });

  test('smaller offline files get the chosen bitrate even for matching codecs',
      () {
    for (final (format, codec, encoder) in [
      (MusicDownloadFormat.mp3, 'mp3', 'libmp3lame'),
      (MusicDownloadFormat.opus, 'opus', 'libopus'),
      (MusicDownloadFormat.m4a, 'aac', 'aac'),
    ]) {
      for (final (quality, bitrate) in [
        (MusicOfflineQuality.balanced, '128000'),
        (MusicOfflineQuality.dataSaver, '64000'),
      ]) {
        final args = musicMuxArguments(
            input: '/tmp/input',
            output: '/tmp/song.${format.extension}',
            inputFormat: format,
            sourceCodec: codec,
            video: download.copyWith(
              musicFormat: format,
              musicPolicy: MusicOfflinePolicy(quality: quality),
            ));
        expect(args, containsAllInOrder(['-c:a', encoder, '-b:a', bitrate]));
      }
    }
  });

  test('AAC and Vorbis can be converted to Opus', () {
    for (final codec in ['aac', 'vorbis']) {
      final args = musicMuxArguments(
          input: '/tmp/input',
          output: '/tmp/song.ogg',
          sourceCodec: codec,
          video: download.copyWith(
              musicFormat: MusicDownloadFormat.opus,
              container: codec == 'aac'
                  ? DownloadContainer.mp4
                  : DownloadContainer.webm));
      expect(
          args,
          containsAllInOrder(
              ['-c:a', 'libopus', '-b:a', '256k', '-f', 'opus']));
    }
  });

  test('private MP3 and Opus can be exported as M4A', () {
    for (final input in [MusicDownloadFormat.mp3, MusicDownloadFormat.opus]) {
      final args = musicMuxArguments(
          input: '/tmp/input',
          output: '/tmp/song.m4a',
          inputFormat: input,
          video: download.copyWith(musicFormat: MusicDownloadFormat.m4a));
      expect(
          args,
          containsAllInOrder([
            '-f',
            input == MusicDownloadFormat.mp3 ? 'mp3' : 'ogg',
            '-c:a',
            'aac',
            '-b:a',
            '320k',
            '-f',
            'ipod'
          ]));
    }
  });

  test('SponsorBlock keeps uncovered audio and re-encodes all export formats',
      () {
    final edit = SponsorAudioEdit(
      sourceDuration: const Duration(seconds: 12),
      categories: {
        SponsorSegmentType.sponsor,
        SponsorSegmentType.musicOffTopic
      },
      segments: [
        SponsorSegment('skip', [3, 5], SponsorSegmentType.sponsor),
        SponsorSegment('skip', [4.5, 6], SponsorSegmentType.musicOffTopic),
        SponsorSegment('skip', [-4, 1], SponsorSegmentType.sponsor),
        SponsorSegment('skip', [11, 15], SponsorSegmentType.sponsor),
        SponsorSegment('skip', [1, 3], SponsorSegmentType.intro),
        SponsorSegment('mute', [7, 8], SponsorSegmentType.sponsor),
        SponsorSegment(
            'skip', [0, double.infinity], SponsorSegmentType.sponsor),
        SponsorSegment('skip', [10, 9], SponsorSegmentType.sponsor),
      ],
    );
    expect(edit.duration, const Duration(seconds: 7));
    expect(edit.timingSignature, '1000000-3000000,6000000-11000000');
    for (final (format, codec, encoder) in [
      (MusicDownloadFormat.mp3, 'mp3', 'libmp3lame'),
      (MusicDownloadFormat.opus, 'opus', 'libopus'),
      (MusicDownloadFormat.m4a, 'aac', 'aac'),
    ]) {
      final args = musicMuxArguments(
          input: '/tmp/input',
          output: '/tmp/song.${format.extension}',
          inputFormat: format,
          sourceCodec: codec,
          edit: edit,
          video: download.copyWith(musicFormat: format));
      expect(args, containsAllInOrder(['-map', '[edited]', '-c:a', encoder]));
      expect(args, isNot(contains('copy')));
      final filter = args[args.indexOf('-filter_complex') + 1];
      expect(filter, contains('atrim=start=1.000000:end=3.000000'));
      expect(filter, contains('atrim=start=6.000000:end=11.000000'));
      expect(filter, endsWith('concat=n=2:v=0:a=1[edited]'));

      final info = (
        duration: const Duration(milliseconds: 7040),
        codec: codec,
        streamCount: 1,
      );
      expect(edit.matchesOutput(info, format), isTrue);
      expect(
          edit.matchesOutput((
            duration: const Duration(seconds: 12),
            codec: codec,
            streamCount: 1,
          ), format),
          isFalse);
      expect(
          edit.matchesOutput((
            duration: info.duration,
            codec: codec,
            streamCount: 2,
          ), format),
          isFalse);
    }
  });

  test(
      'editing raw Watch audio preserves its WebM or M4A container and timeline',
      () {
    final edit = SponsorAudioEdit(
        sourceDuration: const Duration(seconds: 4),
        categories: {
          SponsorSegmentType.sponsor
        },
        segments: [
          SponsorSegment('skip', [1, 2], SponsorSegmentType.sponsor)
        ]);
    for (final (container, demuxer, muxer, codec, encoder) in [
      (DownloadContainer.webm, 'matroska', 'webm', 'opus', 'libopus'),
      (DownloadContainer.mp4, 'mov', 'ipod', 'aac', 'aac'),
    ]) {
      final video = download.copyWith(container: container);
      final output = '/tmp/download.${video.extension}';
      final args = musicMuxArguments(
          input: '/tmp/source.audio.part',
          output: output,
          video: video,
          edit: edit);
      expect(
          args,
          containsAllInOrder([
            '-protocol_whitelist',
            'file',
            '-f',
            demuxer,
            '-i',
            '/tmp/source.audio.part',
            '-map',
            '[edited]',
            '-c:a',
            encoder,
            '-f',
            muxer,
            output
          ]));
      final info = (duration: edit.duration, codec: codec, streamCount: 1);
      expect(edit.matchesDownloadOutput(info, video), isTrue);
      expect(
          edit.matchesDownloadOutput(
              (duration: edit.duration, codec: 'mp3', streamCount: 1), video),
          isFalse);
    }
  });

  test(
      'SponsorBlock rejects empty edits and avoids splitting one retained span',
      () {
    SponsorAudioEdit create(List<double> range) => SponsorAudioEdit(
          sourceDuration: const Duration(seconds: 10),
          segments: [SponsorSegment('skip', range, SponsorSegmentType.sponsor)],
          categories: {SponsorSegmentType.sponsor},
        );
    expect(() => create([10, 14]), throwsA(isA<NoSponsorAudioSegments>()));
    expect(() => create([-5, 14]), throwsFormatException);
    final edit = create([2, 14]);
    final args = musicMuxArguments(
        input: '/tmp/input',
        output: '/tmp/song.mp3',
        edit: edit,
        video: download);
    final filter = args[args.indexOf('-filter_complex') + 1];
    expect(edit.duration, const Duration(seconds: 2));
    expect(filter,
        '[0:a:0]asetpts=PTS-STARTPTS,atrim=start=0.000000:end=2.000000,asetpts=PTS-STARTPTS[edited]');
  });

  test('export refuses to replace the source file', () {
    expect(
        () => musicMuxArguments(
            input: '/tmp/file', output: '/tmp/./file', video: download),
        throwsArgumentError);
  });

  test('cancellation before mux skips native session creation', () async {
    final token = CancelToken()..cancel();
    await expectLater(
        runDownloadMux([], token), throwsA(same(token.cancelError)));
  });

  test('probe measures the audio track of mixed MP4 and durationless WebM',
      () async {
    const channel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
    const events = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final temporary =
        await Directory.systemTemp.createTemp('audio-probe-test-');
    addTearDown(() => temporary.delete(recursive: true));
    final input =
        await File('${temporary.path}/input.audio.part').writeAsBytes([1]);
    var mixedMp4 = true;
    List<String>? scan;
    File? progress;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'mediaInformationSession':
          return {'sessionId': 1};
        case 'getMediaInformation':
          return {
            'format': {if (mixedMp4) 'duration': '6.000000'},
            'streams': [
              if (mixedMp4) {'codec_type': 'video', 'codec_name': 'h264'},
              {
                'codec_type': 'audio',
                'codec_name': mixedMp4 ? 'aac' : 'opus',
                if (mixedMp4) 'duration': '3.000000',
              }
            ],
          };
        case 'ffmpegSession':
          scan = List<String>.from(call.arguments['arguments'] as List);
          return {'sessionId': 2};
        case 'ffmpegSessionExecute':
          final args = scan!;
          progress = File(args[args.indexOf('-progress') + 1]);
          await progress!.writeAsString(
              'out_time_us=0\nprogress=continue\nout_time_us=6013979\nprogress=end\n');
          return null;
        case 'abstractSessionGetReturnCode':
          return 0;
        default:
          return null;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(events, null);
      messenger.setMockMethodCallHandler(channel, null);
    });
    final mp4 = await probeAudioExport(input.path,
        download.copyWith(container: DownloadContainer.mp4), CancelToken());
    expect(mp4.duration, const Duration(seconds: 3));
    expect(scan, isNull);
    mixedMp4 = false;
    final webm = await probeAudioExport(input.path,
        download.copyWith(container: DownloadContainer.webm), CancelToken());
    expect(webm.duration, const Duration(microseconds: 6013979));
    expect(
        scan,
        containsAllInOrder([
          '-protocol_whitelist',
          'file',
          '-f',
          'matroska',
          '-i',
          input.path,
          '-map',
          '0:a:0',
          '-af',
          'asetpts=PTS-STARTPTS',
          '-f',
          'null'
        ]));
    expect(await progress!.exists(), isFalse);
  });
}
