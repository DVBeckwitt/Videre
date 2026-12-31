import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:ffmpeg_kit_flutter_new_audio/media_information.dart';

import 'download_space.dart';

Future<String> _runTool(
    String name, List<String> arguments, CancelToken token) async {
  if (token.isCancelled) throw token.cancelError!;
  final process =
      await Process.start(name, arguments, environment: {'LC_ALL': 'C'});
  var exited = false;
  token.whenCancel.then((_) {
    if (!exited) process.kill(ProcessSignal.sigkill);
  });
  final output = process.stdout.transform(utf8.decoder).join();
  final outOfSpace = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .fold(false,
          (found, line) => found || line.contains('No space left on device'));
  final status = await process.exitCode;
  exited = true;
  final result = await output;
  final full = await outOfSpace;
  if (token.isCancelled) throw token.cancelError!;
  if (status != 0) {
    if (full) throw const DownloadInsufficientSpace();
    throw ProcessException(
        name, const [], 'Download processing failed', status);
  }
  return result;
}

Future<void> runLinuxMux(List<String> args, CancelToken token) async {
  final localOnly = !args.contains('-protocol_whitelist');
  await _runTool(
      'ffmpeg',
      [
        '-nostdin',
        '-loglevel',
        'error',
        for (final argument in args) ...[
          if (localOnly && argument == '-i') ...['-protocol_whitelist', 'file'],
          argument,
        ],
      ],
      token);
}

Future<MediaInformation> probeLinuxMedia(String input, CancelToken token,
    {String? demuxer}) async {
  final result = await _runTool(
      'ffprobe',
      [
        '-v',
        'error',
        '-of',
        'json',
        '-show_entries',
        'format=duration:stream=codec_type,codec_name,duration,bit_rate,sample_rate',
        '-protocol_whitelist',
        'file',
        if (demuxer != null) ...['-f', demuxer],
        '-i',
        input,
      ],
      token);
  return MediaInformation(jsonDecode(result) as Map<String, dynamic>);
}
