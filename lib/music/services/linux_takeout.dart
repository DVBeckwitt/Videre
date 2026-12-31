import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:archive/archive.dart'
    show InputMemoryStream, ZipDirectory, getCrc32;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../utils/linux_files.dart';
import 'takeout_import.dart';

class LinuxTakeout {
  static const _maxArchive = 64 * 1024 * 1024;
  static const _maxDirectory = 4 * 1024 * 1024;
  static const _maxEntries = 4096;
  static const _invalid = FormatException(
      'Choose a supported Takeout ZIP or an extracted playlist CSV.');
  static const _tooLarge = FormatException(
      'Choose a ZIP up to 64 MiB or a CSV up to 10 MiB. Imported CSV data must total no more than 16 MiB.');

  static Future<List<TakeoutFile>?> pick() async {
    final file = await LinuxFiles.pick(['zip', 'csv']);
    if (file == null) return null;
    return compute(read, file.path);
  }

  static Future<List<TakeoutFile>> read(String path) async {
    final name = p.basename(path);
    final bytes = await LinuxFiles.read(File(path), maxBytes: _maxArchive);
    if (!name.toLowerCase().endsWith('.zip') &&
        !(bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b)) {
      if (!name.toLowerCase().endsWith('.csv')) throw _invalid;
      if (bytes.length > LinuxFiles.maxDocumentBytes) throw _tooLarge;
      return [TakeoutFile(name: name, text: utf8.decode(bytes))];
    }
    final count = _checkDirectory(ByteData.sublistView(bytes));
    final directory = ZipDirectory()..read(InputMemoryStream(bytes));
    if (directory.fileHeaders.length != count) throw _invalid;
    final names = <String>{};
    for (final entry in directory.fileHeaders) {
      final name = entry.filename;
      if (name.length > 1024 ||
          name.startsWith('/') ||
          RegExp(r'[:\\\x00-\x1f]').hasMatch(name) ||
          name.split('/').any((part) => part == '.' || part == '..') ||
          !names.add(name) ||
          entry.file?.filename != name ||
          entry.generalPurposeBitFlag.isOdd ||
          entry.file!.flags.isOdd) {
        throw _invalid;
      }
    }
    final scoped = names.any(_youtubeFolder);
    final results = <TakeoutFile>[];
    var remaining = TakeoutImport.maxBytes;
    for (final entry in directory.fileHeaders) {
      final name = entry.filename;
      if (!name.toLowerCase().endsWith('.csv') ||
          (scoped && !_musicCsv(name))) {
        continue;
      }
      final size = entry.uncompressedSize;
      if (size > LinuxFiles.maxDocumentBytes ||
          size > remaining ||
          results.length >= TakeoutImport.maxFiles) {
        throw _tooLarge;
      }
      final raw = entry.file!.getRawContent();
      if (raw.length != entry.compressedSize) throw _invalid;
      final data = switch (entry.compressionMethod) {
        0 => raw,
        8 => _inflate(raw, size),
        _ => throw _invalid,
      };
      if (data.length != size || getCrc32(data) != entry.crc32) throw _invalid;
      remaining -= data.length;
      results.add(TakeoutFile(name: name, text: utf8.decode(data)));
    }
    if (results.isEmpty) throw _invalid;
    return results;
  }

  static bool _youtubeFolder(String name) =>
      p.posix.dirname(name).toLowerCase().contains('youtube');

  static bool _musicCsv(String path) {
    if (!_youtubeFolder(path)) return false;
    final parts = path.toLowerCase().split('/');
    final name = parts.last.replaceAll(RegExp('[_ ]'), '-');
    return parts.any((part) => part == 'playlists' || part == 'playlist') ||
        name.contains('liked') ||
        name.contains('music') &&
            name.contains('library') &&
            name.contains('song');
  }

  static Uint8List _inflate(Uint8List compressed, int limit) {
    final output = _CsvSink(limit);
    ZLibDecoder(raw: true).startChunkedConversion(output)
      ..add(compressed)
      ..close();
    return output.bytes.takeBytes();
  }

  // Bound allocation before reading the central directory. The mobile
  // importer also rejects split and ZIP64 archives.
  static int _checkDirectory(ByteData bytes) {
    final length = bytes.lengthInBytes;
    int word(int i) => bytes.getUint16(i, Endian.little);
    int dword(int i) => bytes.getUint32(i, Endian.little);
    const endSize = 22;
    final first = length - endSize - 0xffff;
    for (var i = length - endSize; i >= 0 && i >= first; --i) {
      if (dword(i) != ZipDirectory.eocdSignature) continue;
      if (i + endSize + word(i + 20) != length ||
          dword(i + 4) != 0 ||
          word(i + 8) != word(i + 10) ||
          (i >= 20 &&
              dword(i - 20) == ZipDirectory.zip64EocdLocatorSignature)) {
        throw _invalid;
      }
      final count = word(i + 10);
      final size = dword(i + 12);
      if (count > _maxEntries || size > _maxDirectory) throw _tooLarge;
      if (dword(i + 16) + size > i) throw _invalid;
      return count;
    }
    throw _invalid;
  }
}

class _CsvSink extends ByteConversionSink {
  final int limit;
  final bytes = BytesBuilder(copy: false);

  _CsvSink(this.limit);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) throw LinuxTakeout._invalid;
    bytes.add(chunk);
  }

  @override
  void close() {}
}
