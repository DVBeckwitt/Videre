import 'dart:io';

import 'package:clipious/player/linux_audio.dart';
import 'package:just_audio/just_audio.dart';

/// Runs in the native Flutter smoke binary with its generated local MP4.
Future<void> smokeLinuxAudio(String path) async {
  initializeLinuxAudio();
  final decoder = AudioPlayer(useProxyForRequestHeaders: false);
  try {
    await decoder.setVolume(0);
    await decoder.setAudioSource(ProgressiveAudioSource(Uri.file(path)));
    if (decoder.processingState != ProcessingState.ready || decoder.playing) {
      throw StateError('Linux audio did not prepare paused');
    }
    final progress = decoder.playbackEventStream.firstWhere((event) =>
        event.processingState == ProcessingState.ready &&
        event.updatePosition > Duration.zero);
    await decoder.play();
    await progress.timeout(const Duration(seconds: 10));
    await decoder.pause();
    const target = Duration(seconds: 2);
    await decoder.seek(target);
    if (decoder.playing ||
        (decoder.position - target).abs() > const Duration(milliseconds: 100)) {
      throw StateError('Linux audio pause or seek failed');
    }
    final ended = decoder.processingStateStream
        .firstWhere((state) => state == ProcessingState.completed);
    await decoder.play();
    await ended.timeout(const Duration(seconds: 10));
    stdout.writeln('VIDERE_LINUX_AUDIO_READY');
  } finally {
    await decoder.dispose();
  }
}
