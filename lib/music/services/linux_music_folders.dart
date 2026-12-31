import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../desktop/platform.dart';
import '../../downloads/services/download_storage.dart';
import '../models/local_music_root.dart';
import '../models/local_music_scan_report.dart';
import '../models/local_music_track.dart';
import '../models/music_content_advisory.dart';

bool get usesLinuxMusicFolders => isLinuxDesktop;

bool get supportsLocalMusicFiles =>
    usesLinuxMusicFolders ||
    (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

typedef LinuxMusicSelection = Map<String, dynamic>;
typedef LinuxMusicScan = ({
  Map<String, LocalMusicTrack> tracks,
  LocalMusicRootScanReport? report,
  bool partial
});

class LinuxMusicFolders {
  LinuxMusicFolders({
    this.supportDirectory = getApplicationSupportDirectory,
    this.pick = _pick,
    this.probe = _probe,
  });

  final Future<Directory> Function() supportDirectory;
  final Future<String?> Function(String? initialDirectory) pick;
  final Future<Map<String, dynamic>?> Function(String path) probe;
  Future<void> _writes = Future.value();

  static Future<String?> _pick(String? initialDirectory) =>
      getDirectoryPath(initialDirectory: initialDirectory);

  Future<File> get _preferences async =>
      File(p.join((await supportDirectory()).path, 'music-folders.json'));

  Future<LinuxMusicSelection> read() async {
    final file = await _preferences;
    if (!await file.exists()) return {'roots': []};
    final settings = jsonDecode(await file.readAsString());
    if (settings is! LinuxMusicSelection || settings['roots'] is! List) {
      throw const FormatException('Invalid music folder settings');
    }
    return settings;
  }

  Future<LinuxMusicSelection> _update(
      void Function(LinuxMusicSelection) change) {
    final saved = _writes.then((_) async {
      final settings = await read();
      change(settings);
      final file = await _preferences;
      await file.parent.create(recursive: true);
      final pending = File(p.setExtension(file.path, '.tmp'));
      await pending.writeAsString(jsonEncode(settings), flush: true);
      await pending.rename(file.path);
      return settings;
    });
    _writes = saved.then<void>((_) {}, onError: (Object _) {});
    return saved;
  }

  Future<LinuxMusicSelection?> choose(Uri? initial) async {
    final picked = await pick(initial?.toFilePath());
    if (picked == null) return null;
    final directory = Directory(await Directory(picked).resolveSymbolicLinks());
    if (!await accessible(directory.uri)) {
      throw PlatformException(code: 'FOLDER_UNAVAILABLE');
    }
    final uri = directory.uri.toString();
    return _update((settings) {
      final roots = settings['roots'] as List;
      if (roots.any((root) => root['uri'] == uri)) return;
      roots.add({
        'uri': uri,
        'name': p.basename(directory.path),
        'selectionId': const Uuid().v4(),
      });
      settings['selectionId'] = const Uuid().v4();
    });
  }

  Future<LinuxMusicSelection> forget([Uri? uri]) => _update((settings) {
        final roots = settings['roots'] as List;
        roots.removeWhere(
            (root) => uri == null || root['uri'] == uri.toString());
        settings['selectionId'] = roots.isEmpty ? null : const Uuid().v4();
      });

  Future<void> setAutomaticScan(bool enabled) async {
    try {
      await _update((settings) => settings['automaticScan'] = enabled);
    } on IOException {
      throw PlatformException(code: 'FOLDER_UNAVAILABLE');
    }
  }

  static bool validFileUri(Uri uri) =>
      uri.scheme == 'file' &&
      uri.authority.isEmpty &&
      uri.hasAbsolutePath &&
      !uri.hasQuery &&
      !uri.hasFragment;

  static Future<bool> accessible(Uri uri) async {
    if (!validFileUri(uri)) return false;
    try {
      final directory = Directory.fromUri(uri);
      if (!p.equals(directory.path, await directory.resolveSymbolicLinks())) {
        return false;
      }
      await directory.list(followLinks: false).take(1).drain<void>();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static String _digest(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  static String _revision(File file, FileStat stat) => _digest(jsonEncode([
        file.uri.toString(),
        stat.size,
        stat.modified.microsecondsSinceEpoch,
        stat.changed.microsecondsSinceEpoch,
      ]));

  static Future<bool> current(LocalMusicTrack track) async {
    final root = track.sourceUri;
    final uri = Uri.tryParse(track.uri);
    if (root == null ||
        !validFileUri(root) ||
        uri == null ||
        !validFileUri(uri)) {
      return false;
    }
    try {
      final file = File.fromUri(uri);
      if (!p.isWithin(root.toFilePath(), file.path) ||
          !p.equals(file.path, await file.resolveSymbolicLinks())) {
        return false;
      }
      final stat = await file.stat();
      return stat.type == FileSystemEntityType.file &&
          _revision(file, stat) == track.visibilityKey;
    } on FileSystemException {
      return false;
    }
  }

  static Future<Map<String, List<LocalMusicTrack>>?> aliases(
      List<MusicFileProbe> documents,
      List<LocalMusicTrack> tracks,
      bool Function() current) async {
    final matches = <String, List<LocalMusicTrack>>{};
    final bySize = <int, List<LocalMusicTrack>>{};
    for (final track in tracks) {
      if (track.sizeBytes case final size?) {
        (bySize[size] ??= []).add(track);
      }
    }
    try {
      for (final document in documents) {
        final uri = Uri.tryParse(document.uri);
        if (uri == null || !validFileUri(uri)) return null;
        for (final track
            in bySize[document.byteLength] ?? const <LocalMusicTrack>[]) {
          if (!current()) return null;
          if (await FileSystemEntity.identical(
              uri.toFilePath(), Uri.parse(track.uri).toFilePath())) {
            (matches[document.download.videoId] ??= []).add(track);
          }
        }
      }
      return current() ? matches : null;
    } on FileSystemException {
      return null;
    }
  }

  static const _extensions = {
    '.aac',
    '.aif',
    '.aiff',
    '.alac',
    '.ape',
    '.flac',
    '.m4a',
    '.m4b',
    '.mp3',
    '.oga',
    '.ogg',
    '.opus',
    '.wav',
    '.webm',
    '.wma',
    '.wv',
  };

  Future<LinuxMusicScan?> scan(
    LocalMusicRoot root, {
    required Iterable<LocalMusicTrack> previous,
    required bool Function() active,
    required bool force,
    required void Function(List<LocalMusicTrack>) onBatch,
  }) async {
    if (!await accessible(root.uri)) {
      throw PlatformException(code: 'FOLDER_UNAVAILABLE');
    }
    final folder = Directory.fromUri(root.uri);
    final old = {
      if (!force)
        for (final track in previous) track.uri: track
    };
    final tracks = <String, LocalMusicTrack>{};
    final skipped = <Map<String, String>>[];
    var skippedCount = 0;
    var partial = false;
    void skip(File file, String reason) {
      skippedCount++;
      if (skipped.length < 100) {
        skipped.add({'name': p.basename(file.path), 'reason': reason});
      }
    }

    Future<LocalMusicTrack?> index(File file) async {
      try {
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file ||
            stat.size == 0 ||
            !p.equals(file.path, await file.resolveSymbolicLinks())) {
          skip(file, 'missingDetails');
          return null;
        }
        final revision = _revision(file, stat);
        final cached = old[file.uri.toString()];
        if (cached?.visibilityKey == revision) return cached;
        final info = await probe(file.path);
        final track =
            info == null ? null : _track(file, folder, stat, revision, info);
        if (track != null && await current(track)) return track;
        skip(file, 'missingDetails');
      } on FileSystemException {
        skip(file, 'missingDetails');
      }
      return null;
    }

    final batch = <File>[];
    Future<void> flush() async {
      final results = await Future.wait(batch.map(index));
      batch.clear();
      if (!active()) return;
      final ready = results.nonNulls.toList();
      for (final track in ready) {
        tracks[track.playbackId] = track;
      }
      if (ready.isNotEmpty) onBatch(ready);
    }

    final entries = folder
        .list(recursive: true, followLinks: false)
        .handleError((Object _) {
      partial = true;
    }, test: (error) => error is FileSystemException);
    await for (final entry in entries) {
      if (!active()) return null;
      if (entry is! File) continue;
      final extension = p.extension(entry.path).toLowerCase();
      if (!_extensions.contains(extension)) {
        skip(
            entry,
            const {'.m3u', '.m3u8', '.pls'}.contains(extension)
                ? 'playlist'
                : 'unsupportedType');
        continue;
      }
      batch.add(entry);
      if (batch.length >= 4) await flush();
    }
    if (batch.isNotEmpty && active()) await flush();
    if (!active()) return null;
    if (!await accessible(root.uri)) {
      throw PlatformException(code: 'FOLDER_UNAVAILABLE');
    }
    return (
      tracks: tracks,
      partial: partial,
      report: LocalMusicRootScanReport.fromResult(
          root, {'skippedCount': skippedCount, 'skippedFiles': skipped})
    );
  }

  static Future<Map<String, dynamic>?> _probe(String path) async {
    const tags =
        'title,artist,album,album_artist,track,disc,genre,date,itunesadvisory';
    final process = await Process.start('ffprobe', [
      '-v',
      'error',
      '-protocol_whitelist',
      'file',
      '-format_whitelist',
      'aac,aiff,ape,asf,flac,matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,mp3,ogg,wav,wv',
      '-show_entries',
      'format=duration:format_tags=$tags:stream=codec_type,duration:stream_disposition=attached_pic:stream_tags=$tags',
      '-of',
      'json',
      '-i',
      path,
    ]);
    final timeout = Timer(
        const Duration(seconds: 10), () => process.kill(ProcessSignal.sigkill));
    try {
      final (data, _) = await (
        process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .join(),
        process.stderr.drain<void>()
      ).wait;
      if (await process.exitCode != 0) return null;
      return jsonDecode(data) as Map<String, dynamic>;
    } on FormatException {
      return null;
    } finally {
      timeout.cancel();
    }
  }

  static LocalMusicTrack? _track(File file, Directory folder, FileStat stat,
      String revision, Map<String, dynamic> info) {
    final streams = (info['streams'] as List?)?.whereType<Map>() ?? const [];
    final audio = streams.where((s) => s['codec_type'] == 'audio').firstOrNull;
    if (audio == null ||
        streams.any((s) =>
            s['codec_type'] == 'video' &&
            s['disposition']?['attached_pic'] != 1)) {
      return null;
    }
    final format = info['format'] as Map?;
    final tags = <String, String>{};
    for (final source in [audio['tags'], format?['tags']]) {
      if (source is! Map) continue;
      for (final item in source.entries) {
        final value = item.value.toString().trim();
        if (value.isNotEmpty && value.length <= 1024) {
          tags[item.key.toString().toLowerCase()] = value;
        }
      }
    }
    int? number(String key) => int.tryParse(tags[key]?.split('/').first ?? '');
    final duration =
        double.tryParse((format?['duration'] ?? audio['duration']).toString());
    if (duration == null || !duration.isFinite || duration <= 0) return null;
    final locations = <LocalMusicFolderLocation>[];
    var dir = folder.path;
    final relative = p.relative(file.parent.path, from: dir);
    final names = [p.basename(dir)];
    locations.add(LocalMusicFolderLocation(_digest(dir), names.first));
    if (relative != '.') {
      for (final part in p.split(relative)) {
        dir = p.join(dir, part);
        names.add(part);
        locations
            .add(LocalMusicFolderLocation(_digest(dir), names.join(' / ')));
      }
    }
    final album = tags['album'];
    final albumArtist = tags['album_artist'] ?? tags['artist'];
    return LocalMusicTrack(
      uri: file.uri.toString(),
      sourceUri: folder.uri,
      fileName: p.basename(file.path),
      title: tags['title'] ?? p.basenameWithoutExtension(file.path),
      artist: tags['artist'],
      album: album,
      albumKey: album == null || albumArtist == null
          ? null
          : _digest(
              jsonEncode([file.parent.uri.toString(), albumArtist, album])),
      albumArtist: tags['album_artist'],
      genre: tags['genre'],
      contentAdvisory:
          MusicContentAdvisory.fromPlatformCode(number('itunesadvisory')),
      releaseDate: tags['date'],
      trackNumber: number('track'),
      discNumber: number('disc'),
      durationMs: (duration * 1000).round(),
      sizeBytes: stat.size,
      dateModified: stat.modified,
      folderLocations: List.unmodifiable(locations),
      visibilityKey: revision,
    );
  }
}
