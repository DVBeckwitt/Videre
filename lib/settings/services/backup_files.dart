import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../utils/app_storage.dart';
import '../../utils/backup.dart';
import '../../utils/linux_files.dart';

Future<File?> _pick(String? name) => LinuxFiles.pick(['json'], name: name);

class BackupFiles {
  const BackupFiles({this.pick = _pick});

  final Future<File?> Function(String? name) pick;
  static const _channel = MethodChannel('videre/files');
  static const _tooLarge = FormatException('The file is larger than 10 MiB.');

  Future<String?> open(bool Function() isCurrent) async {
    if (!usesLinuxStorage) return _channel.invokeMethod<String>('open');
    final selected = await pick(null);
    if (selected == null || !isCurrent()) return null;
    final bytes =
        await LinuxFiles.read(selected, maxBytes: UserBackup.maxBytes);
    return isCurrent() ? utf8.decode(bytes) : null;
  }

  Future<bool> save(String name, String text, bool Function() isCurrent) async {
    if (!usesLinuxStorage) {
      return await _channel
              .invokeMethod<bool>('save', {'name': name, 'text': text}) ==
          true;
    }
    final bytes = utf8.encode(text);
    if (bytes.length > UserBackup.maxBytes) throw _tooLarge;
    final selected = await pick(name);
    return selected != null &&
        await LinuxFiles.write(selected, bytes, isCurrent);
  }
}
