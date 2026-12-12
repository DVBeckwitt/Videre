import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:native_stack_traces/elf.dart';
import 'package:native_stack_traces/native_stack_traces.dart';

const _architectures = {
  'armeabi-v7a': 'arm',
  'arm64-v8a': 'arm64',
  'x86_64': 'x64',
};

// Each release command can regenerate the same symbol files. Check the actual
// packaged snapshots before using one set for the splits, universal APK and AAB.
void _checkBuildIds(String path, Map<String, String> expected) {
  final input = InputFileStream(path);
  try {
    final package = ZipDecoder().decodeStream(input);
    final prefix = path.endsWith('.aab') ? 'base/' : '';
    for (final entry in expected.entries) {
      final name = '${prefix}lib/${entry.key}/libapp.so';
      final snapshot = package.find(name);
      if (snapshot == null ||
          Elf.fromBuffer(snapshot.content)?.buildId != entry.value) {
        throw StateError(
            'Missing or mismatched Dart symbols for $path ($name)');
      }
    }
  } finally {
    input.closeSync();
  }
}

void main(List<String> args) {
  final destination = Directory(args.single);
  final version = RegExp(r'^version: ([\w.-]+\+\d+)\s*$', multiLine: true)
      .firstMatch(File('pubspec.yaml').readAsStringSync())
      ?.group(1);
  if (version == null) {
    throw FormatException('Missing Videre version and build');
  }

  const outputs = 'build/app/outputs';
  const apk = '$outputs/flutter-apk';
  final symbols = Archive();
  final ids = <String, String>{};
  for (final entry in _architectures.entries) {
    final name = 'app.android-${entry.value}.symbols';
    final file = File('build/dart-symbols/$version/$name');
    final bytes = file.readAsBytesSync();
    final id = Dwarf.fromBytes(bytes)?.buildId();
    if (id == null || id.isEmpty) {
      throw StateError('Invalid Dart debug information in ${file.path}');
    }
    _checkBuildIds('$apk/app-${entry.key}-release.apk', {entry.key: id});
    ids[entry.key] = id;
    symbols.addFile(ArchiveFile.bytes(name, bytes));
  }
  _checkBuildIds('$apk/app-release.apk', ids);
  _checkBuildIds('$outputs/bundle/release/app-release.aab', ids);

  final manifest = '${const JsonEncoder.withIndent('  ').convert(ids)}\n';
  symbols.addFile(ArchiveFile.string('build-ids.json', manifest));
  final key = sha256.convert(utf8.encode(manifest)).toString().substring(0, 12);
  final label = version.replaceAll('+', '-');
  destination.createSync(recursive: true);
  final zip = File('${destination.path}/dart-symbols-$label-$key.zip');
  zip.writeAsBytesSync(ZipEncoder().encode(symbols));
  stdout.writeln('Verified and archived Dart symbols in ${zip.path}');
}
