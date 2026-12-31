import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:media_kit_video/media_kit_video.dart' as video;
import 'package:river_player/river_player.dart';
import 'package:river_player/src/video_player/video_player.dart';

import '../../../test/player/linux_audio_smoke.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    kit.MediaKit.ensureInitialized();
    await _checkPlayback().timeout(const Duration(seconds: 45));
    stdout.writeln('VIDERE_LINUX_VIDEO_OK');
    await stdout.flush();
    exit(0);
  } catch (error, stack) {
    stderr.writeln('Linux playback failed: $error\n$stack');
    await stderr.flush();
    exit(1);
  }
}

Future<void> _checkPlayback() async {
  if (VideoPlayerPlatform.instance is! LinuxVideoPlayer) {
    throw StateError('Linux playback backend was not selected');
  }
  const path = String.fromEnvironment('VIDERE_VIDEO_FIXTURE');
  if (path.isEmpty || !await File(path).exists()) {
    throw StateError('The synthetic video fixture is missing');
  }
  final controller = VideoPlayerController();
  runApp(MaterialApp(home: Scaffold(body: VideoPlayer(controller))));
  try {
    await controller.setFileDataSource(File(path));
    if (controller.value.size != const Size(320, 180) ||
        controller.value.duration! < const Duration(seconds: 3)) {
      throw StateError('Unexpected video metadata');
    }
    await WidgetsBinding.instance.endOfFrame;
    video.VideoController? output;
    void findVideo(Element element) {
      if (element.widget case video.Video(:final controller)) {
        output = controller;
        return;
      }
      element.visitChildren(findVideo);
    }

    findVideo(WidgetsBinding.instance.rootElement!);
    final display = output;
    if (display == null) throw StateError('Missing video view');
    await controller.setVolume(0.25);
    await controller.setSpeed(1.25);
    await controller.play();
    await display.waitUntilFirstFrameRendered;
    await controller.nativePositionStream.firstWhere((p) => p > Duration.zero);
    final state = display.player.state;
    if (display.id.value == null ||
        !state.tracks.audio
            .any((track) => track.id != 'no' && track.id != 'auto') ||
        (state.volume - 25).abs() > 0.1 ||
        (state.rate - 1.25).abs() > 0.01) {
      throw StateError('Decoder output or controls unavailable');
    }
    await controller.pause();
    if (display.player.state.playing) throw StateError('Pause failed');
    const target = Duration(seconds: 2);
    await controller.seekTo(target);
    final ended = controller.videoEventStreamController.stream
        .firstWhere((event) => event.eventType == VideoEventType.completed);
    await controller.play();
    await controller.nativePositionStream.firstWhere((p) => p > target);
    await ended;
    if (controller.value.hasError || controller.value.isPlaying) {
      throw StateError('Playback did not finish cleanly');
    }
  } finally {
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    await controller.dispose();
  }
  await smokeLinuxAudio(path);
}
