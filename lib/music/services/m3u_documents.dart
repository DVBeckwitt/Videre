import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../desktop/platform.dart';
import '../../utils/linux_files.dart';
import 'm3u_playlist.dart';

typedef M3uInput = ({String name, String text, M3uLocation? location});
typedef M3uOutput = ({String token, M3uLocation? location});

class M3uDocuments {
  static const _files = MethodChannel('videre/files');
  static const _extensions = ['m3u', 'm3u8'];
  static final _pending = <String, File>{};

  static Future<M3uInput?> open() async {
    if (isLinuxDesktop) {
      final file = await LinuxFiles.pick(_extensions);
      if (file == null) return null;
      final bytes =
          await LinuxFiles.read(file, maxBytes: LinuxFiles.maxDocumentBytes);
      return (
        name: p.basename(file.path),
        text: utf8.decode(bytes),
        location: linuxM3uLocation(file.uri)
      );
    }
    final result = await _files.invokeMapMethod<String, Object?>('openM3u');
    if (result == null) return null;
    return (
      name: result['name'] as String,
      text: result['text'] as String,
      location: m3uLocation(result['location']),
    );
  }

  static Future<M3uOutput?> create(String title) async {
    final safe = title.replaceAll(RegExp(r'[\x00-\x1f\x7f/\\]'), '_').trim();
    final name =
        safe.isEmpty ? 'Playlist' : String.fromCharCodes(safe.runes.take(120));
    if (isLinuxDesktop) {
      final file = await LinuxFiles.pick(_extensions, name: '$name.m3u8');
      if (file == null) return null;
      final token = const Uuid().v4();
      _pending[token] = file;
      return (token: token, location: linuxM3uLocation(file.uri));
    }
    final result = await _files
        .invokeMapMethod<String, Object?>('createM3u', {'name': '$name.m3u8'});
    if (result == null) return null;
    return (
      token: result['token'] as String,
      location: m3uLocation(result['location'])
    );
  }

  static Future<void> write(M3uOutput output, List<String> paths,
      {required bool Function() isCurrent}) async {
    final text = '#EXTM3U\n${paths.join('\n')}\n';
    if (isLinuxDesktop) {
      final file = _pending.remove(output.token);
      final bytes = utf8.encode(text);
      if (file == null ||
          bytes.length > LinuxFiles.maxDocumentBytes ||
          !await LinuxFiles.write(file, bytes, isCurrent)) {
        throw StateError('Could not save the playlist');
      }
      return;
    }
    await _files.invokeMethod<void>('writeM3u', {
      'token': output.token,
      'text': text,
    });
  }

  static Future<void> discard(M3uOutput output) async {
    if (isLinuxDesktop) {
      _pending.remove(output.token);
      return;
    }
    try {
      await _files.invokeMethod<void>('cancelM3uSave', {'token': output.token});
    } on PlatformException catch (error) {
      if (error.code != 'M3U_OUTPUT_CLOSED') rethrow;
    }
  }
}
