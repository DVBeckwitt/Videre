part of 'download_storage.dart';

class _LinuxStorage {
  static String? path(String? value) {
    final uri = value == null ? null : Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'file' ||
        uri.authority.isNotEmpty ||
        !uri.hasAbsolutePath ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    try {
      final path = uri.toFilePath();
      return p.isAbsolute(path) && !path.contains('\x00')
          ? p.normalize(path)
          : null;
    } on UnsupportedError {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static PlatformException get inaccessible =>
      PlatformException(code: 'DOWNLOAD_STORAGE');

  static Future<Directory> folder(String? uri) async {
    final directory = path(uri);
    if (directory == null) throw inaccessible;
    final target = Directory(directory);
    if (!await target.exists() ||
        !p.equals(directory, await target.resolveSymbolicLinks())) {
      throw inaccessible;
    }
    return target;
  }

  static Future<File> document(String uri, String? folderUri) async {
    final owner = await folder(folderUri);
    final file = path(uri);
    if (file == null || !p.equals(owner.path, p.dirname(file))) {
      throw inaccessible;
    }
    final type = await FileSystemEntity.type(file, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw inaccessible;
    }
    return File(file);
  }

  static Future<DownloadFolder?> pick(String? initialUri) async {
    final selected = await getDirectoryPath(initialDirectory: path(initialUri));
    if (selected == null) return null;
    final directory = await Directory(selected).resolveSymbolicLinks();
    return DownloadFolder(
        Directory(directory).uri.toString(), p.basename(directory));
  }

  static Future<String> reserve(
      String folderUri, String? existing, String name) async {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        p.basename(name) != name ||
        name.contains('\x00')) {
      throw inaccessible;
    }
    final root = await folder(folderUri);
    if (existing != null) {
      final file = await document(existing, folderUri);
      if (await file.exists() && await file.length() == 0) return existing;
    }
    var file = File(p.join(root.path, name));
    try {
      await file.create(exclusive: true);
    } on PathExistsException {
      final unique =
          '${p.basenameWithoutExtension(name)}-${const Uuid().v4()}${p.extension(name)}';
      file = await File(p.join(root.path, unique)).create(exclusive: true);
    }
    return file.uri.toString();
  }

  static Future<void> transfer(File source, File destination, CancelToken token,
      {bool reserved = false}) async {
    if (token.isCancelled) throw token.cancelError!;
    if (p.equals(source.path, destination.path)) throw inaccessible;
    final directory = await destination.parent.createTemp('.videre-');
    final staged = File(p.join(directory.path, 'transfer'));
    try {
      await source.openRead().map((chunk) {
        if (token.isCancelled) throw token.cancelError!;
        return chunk;
      }).pipe(staged.openWrite());
      if (await staged.length() == 0) throw inaccessible;
      if (reserved &&
          (await FileSystemEntity.type(destination.path, followLinks: false) !=
                  FileSystemEntityType.file ||
              await destination.length() != 0)) {
        throw inaccessible;
      }
      if (token.isCancelled) throw token.cancelError!;
      await staged.rename(destination.path);
    } finally {
      if (await staged.exists()) await staged.delete();
      await directory.delete();
    }
  }

  static Future<void> remove(String uri, String? owner,
      {required bool pendingOnly, String? expectedSha256}) async {
    final file = await document(uri, owner);
    if (!await file.exists()) return;
    if (await file.length() != 0) {
      if (pendingOnly) return;
      if (expectedSha256 != null &&
          (await localDownloadIntegrity(file.path)).sha256 != expectedSha256) {
        throw inaccessible;
      }
    }
    await file.delete();
  }

  static Future<DownloadCapacity?> capacity(String value) async {
    final local = path(value) ?? value;
    if (!p.isAbsolute(local)) return null;
    try {
      var target = local;
      while (await FileSystemEntity.type(target) ==
          FileSystemEntityType.notFound) {
        final parent = p.dirname(target);
        if (parent == target) return null;
        target = parent;
      }
      final info = await Process.run(
          'df', ['-B1', '--output=source,avail', '--', target],
          environment: {'LC_ALL': 'C'});
      if (info.exitCode != 0) return null;
      final lines = const LineSplitter().convert(info.stdout as String);
      if (lines.length != 2) return null;
      final row = RegExp(r'^(.+?)\s+(\d+)$').firstMatch(lines.last.trim());
      if (row == null) return null;
      return (volume: row[1]!, availableBytes: int.parse(row[2]!));
    } on Exception {
      return null;
    }
  }

  static Future<DownloadFileProbe?> probe(DownloadedVideo file, String uri,
      {required bool includeDates, String? expectedSha256}) async {
    final destination =
        file.folderUri ?? File.fromUri(Uri.parse(uri)).parent.uri.toString();
    final owned = await document(uri, destination);
    final stat = await owned.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        (file.playbackProvenance != null &&
            file.playbackProvenance!.byteLength != stat.size)) {
      return null;
    }
    if (expectedSha256 != null) {
      final integrity = await localDownloadIntegrity(owned.path);
      if (integrity.sha256 != expectedSha256 ||
          integrity.byteLength != stat.size) {
        return null;
      }
    } else {
      final handle = await owned.open();
      await handle.close();
    }
    final after = await owned.stat();
    if (after.size != stat.size ||
        after.modified != stat.modified ||
        after.changed != stat.changed) {
      return null;
    }
    final stamp = jsonEncode([
      uri,
      stat.size,
      stat.modified.microsecondsSinceEpoch,
      stat.changed.microsecondsSinceEpoch
    ]);
    return (
      download: file,
      uri: uri,
      identity: sha256.convert(utf8.encode(stamp)).toString(),
      byteLength: stat.size,
      dateAdded: null,
      dateModified: includeDates ? stat.modified.toUtc() : null,
    );
  }

  static Future<MusicFileAudioFormat?> audioFormat(String uri) async {
    final file = path(uri);
    if (file == null) return null;
    try {
      final probe = await probeLinuxMedia(file, CancelToken());
      final audio = probe
          .getStreams()
          .where((stream) => stream.getType() == 'audio')
          .firstOrNull;
      if (audio == null) return null;
      return MusicFileAudioFormat.fromChannel({
        'codecMimeType': switch (audio.getCodec()) {
          'mp3' => 'audio/mpeg',
          'aac' => 'audio/mp4a-latm',
          final String codec => 'audio/$codec',
          _ => null,
        },
        'bitrateBps': int.tryParse(audio.getBitrate() ?? ''),
        'sampleRateHz': int.tryParse(audio.getSampleRate() ?? ''),
      });
    } on Exception {
      return null;
    }
  }
}
