import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;

class LinuxFiles {
  static const maxDocumentBytes = 10 * 1024 * 1024;

  static Future<File?> pick(List<String> extensions, {String? name}) async {
    final types = [
      XTypeGroup(
          label: extensions.join(', ').toUpperCase(), extensions: extensions)
    ];
    final path = name == null
        ? (await openFile(acceptedTypeGroups: types))?.path
        : (await getSaveLocation(
                acceptedTypeGroups: types, suggestedName: p.basename(name)))
            ?.path;
    return path == null ? null : File(path);
  }

  static Future<Uint8List> read(File file, {required int maxBytes}) async {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw const FormatException('Select a regular file.');
    }
    const tooLarge = FormatException('The file exceeds the size limit.');
    if (stat.size > maxBytes) throw tooLarge;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, maxBytes + 1)) {
      if (bytes.length + chunk.length > maxBytes) throw tooLarge;
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  static Future<Uint8List?> openBytes(List<String> extensions,
      {int maxBytes = maxDocumentBytes}) async {
    final file = await pick(extensions);
    return file == null ? null : await read(file, maxBytes: maxBytes);
  }

  static Future<String?> openText(List<String> extensions,
      {int maxBytes = maxDocumentBytes}) async {
    final bytes = await openBytes(extensions, maxBytes: maxBytes);
    return bytes == null ? null : utf8.decode(bytes);
  }

  static Future<bool> saveText(
      String name, String text, bool Function() isCurrent) async {
    if (!isCurrent()) return false;
    final bytes = utf8.encode(text);
    if (bytes.length > maxDocumentBytes) {
      throw const FormatException('The file exceeds the size limit.');
    }
    final file = await pick([p.extension(name).substring(1)], name: name);
    return file != null && await write(file, bytes, isCurrent);
  }

  static Future<bool> write(
      File file, List<int> bytes, bool Function() isCurrent) async {
    if (!isCurrent()) return false;
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const FormatException('Select a regular file.');
    }
    final temporary = await file.parent.createTemp('.videre-');
    final staged = File(p.join(temporary.path, 'export'));
    try {
      await staged.writeAsBytes(bytes, flush: true);
      if (!isCurrent()) return false;
      await staged.rename(file.path);
      return true;
    } finally {
      if (await staged.exists()) await staged.delete();
      await temporary.delete();
    }
  }
}
