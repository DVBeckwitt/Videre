import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart' show getDirectoryPath;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../music/models/music_file_audio_format.dart';
import '../models/downloaded_video.dart';
import '../../utils/app_storage.dart';
import 'linux_media_tools.dart';

part 'linux_download_storage.dart';

const downloadFolderSetting = 'download-folder';

Future<({int byteLength, String sha256})> localDownloadIntegrity(String path) =>
    Isolate.run(() async {
      final file = File(path);
      final before = await file.stat();
      final digest = await sha256.bind(file.openRead()).first;
      final after = await file.stat();
      if (before.type != FileSystemEntityType.file ||
          before.size <= 0 ||
          before.size != after.size ||
          before.modified != after.modified ||
          before.changed != after.changed) {
        throw const FileSystemException('The downloaded file changed');
      }
      return (byteLength: after.size, sha256: digest.toString());
    });

/// A device-local Android document tree or Linux directory.
class DownloadFolder {
  final String uri;
  final String name;

  const DownloadFolder(this.uri, this.name);

  static DownloadFolder? fromJson(dynamic value) {
    if (value is! Map || value['uri'] is! String || value['name'] is! String) {
      return null;
    }
    final uri = Uri.tryParse(value['uri'] as String);
    if (usesLinuxStorage) {
      return _LinuxStorage.path(value['uri'] as String) == null
          ? null
          : DownloadFolder(value['uri'] as String, value['name'] as String);
    }
    return uri?.scheme == 'content' && uri!.hasAuthority
        ? DownloadFolder(value['uri'] as String, value['name'] as String)
        : null;
  }

  Map<String, String> toJson() => {'uri': uri, 'name': name};
}

typedef DownloadDestination = ({DownloadFolder? folder, bool usePrivate});
typedef DownloadCapacity = ({String volume, int availableBytes});
typedef DownloadFileProbe = ({
  DownloadedVideo download,
  String uri,
  String identity,
  int byteLength,
  DateTime? dateAdded,
  DateTime? dateModified,
});
typedef MusicFileProbe = DownloadFileProbe;

const defaultDownloadDestination = (folder: null, usePrivate: false);
const privateDownloadDestination = (folder: null, usePrivate: true);

/// Device-local choices for new jobs. Each queued job retains its own URI.
class DownloadFolderPreferences {
  final DownloadDestination video;
  final DownloadDestination audio;
  final DownloadFolder? legacyMusicFolder;

  const DownloadFolderPreferences({
    this.video = defaultDownloadDestination,
    this.audio = defaultDownloadDestination,
    this.legacyMusicFolder,
  });

  factory DownloadFolderPreferences.decode(String? raw) {
    try {
      final saved = raw == null ? null : jsonDecode(raw);
      final music =
          saved is Map ? DownloadFolder.fromJson(saved['musicFolder']) : null;
      if (saved is Map &&
          (saved.containsKey('video') || saved.containsKey('audio'))) {
        return DownloadFolderPreferences(
            video: _destination(saved['video']),
            audio: _destination(saved['audio']),
            legacyMusicFolder: music);
      }
      // A single older destination applied to every download. The optional
      // pre-Android-10 Music tree was only a fallback for public song exports.
      final shared = music != null && DownloadFolder.fromJson(saved) == null
          ? defaultDownloadDestination
          : _destination(saved);
      return DownloadFolderPreferences(
          video: shared, audio: shared, legacyMusicFolder: music);
    } on FormatException {
      return const DownloadFolderPreferences(
          video: privateDownloadDestination, audio: privateDownloadDestination);
    }
  }

  static DownloadDestination _destination(dynamic value) {
    if (value == null) return defaultDownloadDestination;
    final folder = DownloadFolder.fromJson(value);
    // A malformed custom preference must never publish a file unintentionally.
    return folder == null
        ? privateDownloadDestination
        : (folder: folder, usePrivate: false);
  }

  String? encode() {
    Object? value(DownloadDestination destination) =>
        destination.folder?.toJson() ??
        (destination.usePrivate ? 'private' : null);
    if (video == defaultDownloadDestination &&
        audio == defaultDownloadDestination &&
        legacyMusicFolder == null) {
      return null;
    }
    return jsonEncode({
      'video': value(video),
      'audio': value(audio),
      if (legacyMusicFolder != null) 'musicFolder': legacyMusicFolder!.toJson(),
    });
  }
}

class DownloadStorage {
  static const _channel = MethodChannel('videre/download_storage');
  static int _nextWrite = 0;
  static final _fileProof = RegExp(r'^[a-f0-9]{64}$');

  static bool _readyDownloadFile(DownloadedVideo file, String profileId) =>
      file.profileId == profileId &&
      file.downloadComplete &&
      !file.downloadFailed &&
      !file.storageFailed &&
      !file.authenticationRequired &&
      DownloadedVideo.isSafeFileId(file.videoId);

  static bool _readyMusicFile(DownloadedVideo file, String profileId) =>
      _readyDownloadFile(file, profileId) &&
      file.audioOnly &&
      file.musicMetadata?.title.trim().isNotEmpty == true;

  static bool isReadyVideoFile(DownloadedVideo file, String profileId) =>
      _readyDownloadFile(file, profileId) &&
      !file.audioOnly &&
      (file.storageUri == null) == (file.folderUri == null);

  Future<String?> musicFileProof(DownloadedVideo file,
          {bool verifyCompletion = false}) async =>
      _readyMusicFile(file, file.profileId)
          ? audioFileProof(file, verifyCompletion: verifyCompletion)
          : null;

  /// Opens the owned audio descriptor, including Watch audio without Music
  /// metadata. Older edits may have a descriptor but no saved output digest.
  Future<String?> audioFileProof(DownloadedVideo file,
      {bool verifyCompletion = false}) async {
    if (!file.audioOnly || !_readyDownloadFile(file, file.profileId)) {
      return null;
    }
    final proofs = await _probeFiles(file.profileId, [file],
        expectedSha256: verifyCompletion
            ? file.verifiedEditedSha256 ?? file.playbackProvenance?.sha256
            : null);
    return proofs.firstOrNull?.identity;
  }

  Future<bool> verifyLinuxDownload(DownloadedVideo file) async {
    if (!usesLinuxStorage || !_readyDownloadFile(file, file.profileId)) {
      return false;
    }
    final checks = await _probeFiles(file.profileId, [file],
        expectedSha256:
            file.verifiedEditedSha256 ?? file.playbackProvenance?.sha256);
    return checks.isNotEmpty;
  }

  /// Checks that completed owned files are still readable and captures an
  /// opaque native descriptor identity without reading their audio bytes.
  Future<List<MusicFileProbe>> probeMusicFiles(
          String profileId, Iterable<DownloadedVideo> downloads,
          {bool includeFileDates = false}) =>
      _probeFiles(
        profileId,
        downloads.where((file) => _readyMusicFile(file, profileId)),
        includeFileDates: includeFileDates,
      );

  /// Probes completed video files through the same owned storage descriptors.
  Future<List<DownloadedVideo>> probeVideoFiles(
      String profileId, Iterable<DownloadedVideo> downloads) async {
    final probes = await _probeFiles(
      profileId,
      downloads.where((file) => isReadyVideoFile(file, profileId)),
    );
    return probes.map((probe) => probe.download).toList();
  }

  /// Shared audio can appear in the device index even without Music tags.
  Future<List<MusicFileProbe>> probeSharedAudioFiles(
          String profileId, Iterable<DownloadedVideo> downloads) =>
      _probeFiles(
          profileId,
          downloads.where((file) =>
              file.audioOnly &&
              file.storageUri != null &&
              _readyDownloadFile(file, profileId)));

  /// Reads audio properties from the verified file for a single inspector.
  Future<
          ({
            String uri,
            String identity,
            int byteLength,
            DateTime? dateAdded,
            DateTime? dateModified,
            MusicFileAudioFormat? audioFormat,
          })?>
      inspectMusicFile(DownloadedVideo file, {String? expectedIdentity}) async {
    final profileId = file.profileId;
    if (kIsWeb ||
        (!usesLinuxStorage &&
            defaultTargetPlatform != TargetPlatform.android) ||
        !_readyMusicFile(file, profileId) ||
        !DownloadedVideo.isSafeFileId(profileId) ||
        (file.storageUri == null) != (file.folderUri == null) ||
        (expectedIdentity != null &&
            _fileProof.stringMatch(expectedIdentity) != expectedIdentity)) {
      return null;
    }

    try {
      final uri = file.storageUri ??
          await PrivateDownloadPaths(profileId, createFolder: false).uri(file);
      if (usesLinuxStorage) {
        final proof = await _LinuxStorage.probe(file, uri, includeDates: true);
        if (proof == null ||
            (expectedIdentity != null && proof.identity != expectedIdentity)) {
          return null;
        }
        final format = await _LinuxStorage.audioFormat(uri);
        final checked =
            await _LinuxStorage.probe(file, uri, includeDates: false);
        if (checked?.identity != proof.identity) return null;
        return (
          uri: uri,
          identity: proof.identity,
          byteLength: proof.byteLength,
          dateAdded: proof.dateAdded,
          dateModified: proof.dateModified,
          audioFormat: format,
        );
      }
      final expectedLength = file.playbackProvenance?.byteLength;
      final available = await _channel.invokeMapMethod<String, Object?>(
        'probeMusicFiles',
        {
          'profileId': profileId,
          'includeAudioFormat': true,
          'includeFileDates': true,
          'files': [
            {
              'key': file.videoId,
              'videoId': file.videoId,
              'uri': uri,
              'folderUri': file.folderUri,
              if (expectedIdentity != null)
                'expectedIdentity': expectedIdentity,
              if (expectedLength != null) 'expectedByteLength': expectedLength,
            },
          ],
        },
      );
      final value = available?[file.videoId];
      if (value is! Map<Object?, Object?>) return null;
      final proof = _fileProbe(file, uri, value);
      if (proof == null ||
          (expectedIdentity != null && proof.identity != expectedIdentity)) {
        return null;
      }
      return (
        uri: proof.uri,
        identity: proof.identity,
        byteLength: proof.byteLength,
        dateAdded: proof.dateAdded,
        dateModified: proof.dateModified,
        audioFormat: MusicFileAudioFormat.fromChannel(value['audioFormat']),
      );
    } on Exception {
      return null;
    }
  }

  static DownloadFileProbe? _fileProbe(
    DownloadedVideo file,
    String uri,
    Object? value,
  ) {
    if (value
        case {
          'identity': final String id,
          'byteLength': final int n,
        } when _fileProof.stringMatch(id) == id && n > 0) {
      final expectedLength = file.playbackProvenance?.byteLength;
      if (expectedLength == null || expectedLength == n) {
        return (
          download: file,
          uri: uri,
          identity: id,
          byteLength: n,
          dateAdded: _probeDate(value['addedMs']),
          dateModified: _probeDate(value['modifiedMs']),
        );
      }
    }
    return null;
  }

  static DateTime? _probeDate(Object? milliseconds) => milliseconds is int &&
          milliseconds > 0 &&
          milliseconds <= 8640000000000000
      ? DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true)
      : null;

  Future<List<DownloadFileProbe>> _probeFiles(
      String profileId, Iterable<DownloadedVideo> downloads,
      {bool includeFileDates = false, String? expectedSha256}) async {
    if (kIsWeb ||
        (!usesLinuxStorage &&
            defaultTargetPlatform != TargetPlatform.android)) {
      return [];
    }
    final paths = PrivateDownloadPaths(profileId, createFolder: false);
    final files = downloads.toList(growable: false);
    final result = <DownloadFileProbe>[];
    for (var start = 0; start < files.length; start += 64) {
      final batch = <String, ({DownloadedVideo file, String uri})>{};
      for (final file in files.skip(start).take(64)) {
        try {
          if ((file.storageUri == null) != (file.folderUri == null)) continue;
          final uri = file.storageUri ?? await paths.uri(file);
          if (usesLinuxStorage) {
            final proof = await _LinuxStorage.probe(file, uri,
                includeDates: includeFileDates, expectedSha256: expectedSha256);
            if (proof != null) result.add(proof);
            continue;
          }
          batch[file.videoId] = (file: file, uri: uri);
        } on Exception {
          // A missing private destination does not affect other downloads.
        }
      }
      if (batch.isEmpty) continue;
      try {
        // The existing channel opens owned descriptors for both media types
        // when no audio properties are requested.
        final available =
            await _channel.invokeMapMethod<String, dynamic>('probeMusicFiles', {
          'profileId': profileId,
          if (includeFileDates) 'includeFileDates': true,
          'files': [
            for (final entry in batch.entries)
              {
                'key': entry.key,
                'videoId': entry.key,
                'uri': entry.value.uri,
                'folderUri': entry.value.file.folderUri,
                if (expectedSha256 != null) 'expectedSha256': expectedSha256,
              },
          ],
        });
        for (final entry in batch.entries) {
          final proof = _fileProbe(
            entry.value.file,
            entry.value.uri,
            available?[entry.key],
          );
          if (proof != null) result.add(proof);
        }
      } on PlatformException {
        // Storage or a provider may become unavailable between reads.
      } on MissingPluginException {
        return [];
      }
    }
    return result;
  }

  /// Opens Android sharing for one current, completed audible rendition.
  Future<bool> shareMusicFile(DownloadedVideo file,
          {String? expectedIdentity,
          required bool Function() isCurrent}) async =>
      await _musicFileAction<bool>('shareMusicFile', file,
          expectedIdentity: expectedIdentity, isCurrent: isCurrent) ??
      false;

  Future<bool> canSetMusicRingtone(DownloadedVideo file,
          {String? expectedIdentity,
          required bool Function() isCurrent}) async =>
      await _musicFileAction<bool>('canSetMusicRingtone', file,
          expectedIdentity: expectedIdentity, isCurrent: isCurrent) ??
      false;

  Future<String?> setMusicRingtone(DownloadedVideo file,
          {String? expectedIdentity, required bool Function() isCurrent}) =>
      _musicFileAction<String>('setMusicRingtone', file,
          expectedIdentity: expectedIdentity, isCurrent: isCurrent);

  Future<T?> _musicFileAction<T>(String method, DownloadedVideo file,
      {String? expectedIdentity, required bool Function() isCurrent}) async {
    final arguments = await musicFileShareArguments(file,
        expectedIdentity: expectedIdentity, isCurrent: isCurrent);
    if (arguments == null || !isCurrent()) return null;
    try {
      return await _channel.invokeMethod<T>(method, {
        ...arguments,
        if (method != 'shareMusicFile') 'title': file.title,
      });
    } on Exception {
      return null;
    }
  }

  /// Serializes a current downloaded rendition for Android's attachment checks.
  Future<Map<String, Object?>?> musicFileShareArguments(DownloadedVideo file,
      {String? expectedIdentity, required bool Function() isCurrent}) async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        !_readyMusicFile(file, file.profileId) ||
        !DownloadedVideo.isSafeFileId(file.profileId) ||
        (file.storageUri == null) != (file.folderUri == null) ||
        (expectedIdentity != null &&
            _fileProof.stringMatch(expectedIdentity) != expectedIdentity) ||
        !isCurrent()) {
      return null;
    }
    try {
      final uri = file.storageUri ??
          await PrivateDownloadPaths(file.profileId, createFolder: false)
              .uri(file);
      if (!isCurrent()) return null;
      return {
        'profileId': file.profileId,
        'videoId': file.videoId,
        'uri': uri,
        'folderUri': file.folderUri,
        'mime': file.mimeType,
        'expectedIdentity': expectedIdentity,
        'expectedSha256':
            file.verifiedEditedSha256 ?? file.playbackProvenance?.sha256,
        'byteLength': file.playbackProvenance?.byteLength,
      };
    } on Exception {
      return null;
    }
  }

  bool get supportsSharedMusic => Platform.isAndroid;

  /// Android 10+ can publish app-owned songs with no storage permission.
  /// Earlier versions need a folder grant through the system picker.
  Future<String?> sharedMusicFolder() => usesLinuxStorage
      ? Future.value(null)
      : _channel.invokeMethod<String>('sharedMusicFolder');

  Future<DownloadFolder?> pickFolder(String? initialUri) async =>
      usesLinuxStorage
          ? await _LinuxStorage.pick(initialUri)
          : DownloadFolder.fromJson(await _channel
              .invokeMethod<dynamic>('pickFolder', {'initialUri': initialUri}));

  /// Returns the free bytes and backing volume for a local path or a
  /// destination Android can identify. A provider may leave capacity unknown.
  Future<DownloadCapacity?> capacityFor(String pathOrUri) async {
    if (usesLinuxStorage) return _LinuxStorage.capacity(pathOrUri);
    try {
      final value = await _channel.invokeMapMethod<String, Object?>(
          'downloadCapacity', {'pathOrUri': pathOrUri});
      if (value
          case {
            'volume': final String volume,
            'availableBytes': final int bytes,
          } when volume.isNotEmpty && bytes >= 0) {
        return (volume: volume, availableBytes: bytes);
      }
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
    return null;
  }

  /// False means the file is missing or empty. A provider/grant failure throws.
  Future<bool> isDocumentPlayable(String uri, {String? folderUri}) async {
    if (usesLinuxStorage) {
      try {
        final file = await _LinuxStorage.document(uri, folderUri);
        if (!await file.exists()) return false;
        final input = await file.open();
        try {
          return await input.length() > 0;
        } finally {
          await input.close();
        }
      } on FileSystemException {
        throw _LinuxStorage.inaccessible;
      }
    }
    final playable = await _channel.invokeMethod<bool>(
        'isDocumentPlayable', {'uri': uri, 'folderUri': folderUri});
    if (playable == null) throw PlatformException(code: 'DOWNLOAD_STORAGE');
    return playable;
  }

  Future<void> checkFolder(String uri) async {
    if (usesLinuxStorage) {
      await _LinuxStorage.folder(uri);
      return;
    }
    await _channel.invokeMethod<void>('checkFolder', {'uri': uri});
  }

  Future<String> prepareDocument(
      String folder, String? existing, String name, String mimeType) async {
    if (usesLinuxStorage) return _LinuxStorage.reserve(folder, existing, name);
    final uri = await _channel.invokeMethod<String>('prepareDocument', {
      'folder': folder,
      'existing': existing,
      'name': name,
      'mime': mimeType,
    });
    if (uri == null || Uri.tryParse(uri)?.scheme != 'content') {
      throw PlatformException(code: 'DOWNLOAD_STORAGE');
    }
    return uri;
  }

  Future<void> writeDocument(String source, String uri, CancelToken token,
      {bool pendingOnly = false, String? folderUri}) async {
    if (usesLinuxStorage) {
      return _LinuxStorage.transfer(
          File(source), await _LinuxStorage.document(uri, folderUri), token,
          reserved: true);
    }
    await _transfer<void>(
        'writeDocument',
        {
          'source': source,
          'uri': uri,
          if (pendingOnly) 'pendingOnly': true,
        },
        token);
  }

  Future<void> readDocument(
      String uri, String folder, String destination, CancelToken token) async {
    if (usesLinuxStorage) {
      return _LinuxStorage.transfer(
          await _LinuxStorage.document(uri, folder), File(destination), token);
    }
    await _transfer<void>('readDocument',
        {'uri': uri, 'folderUri': folder, 'destination': destination}, token);
  }

  Future<T?> _transfer<T>(
      String method, Map<String, Object> arguments, CancelToken token) async {
    final id = '${++_nextWrite}';
    if (token.isCancelled) throw token.cancelError!;
    var finished = false;
    final operation =
        _channel.invokeMethod<T>(method, {...arguments, 'id': id});
    // cancelWrite acknowledges the signal. The original operation settles
    // after native I/O has released its handles.
    token.whenCancel.then((_) async {
      if (finished) return;
      try {
        await _channel.invokeMethod<void>('cancelWrite', {'id': id});
      } on PlatformException {
        // The write reports its own outcome; cancellation must not mask it.
      } on MissingPluginException {
        // The engine may already be shutting down.
      }
    });
    try {
      final value = await operation;
      if (token.isCancelled) throw token.cancelError!;
      return value;
    } on PlatformException {
      if (token.isCancelled) throw token.cancelError!;
      rethrow;
    } finally {
      finished = true;
    }
  }

  Future<void> deleteDocument(String uri,
          {bool pendingOnly = false,
          String? folderUri,
          String? expectedSha256}) =>
      usesLinuxStorage
          ? _LinuxStorage.remove(uri, folderUri,
              pendingOnly: pendingOnly, expectedSha256: expectedSha256)
          : _channel.invokeMethod<void>('deleteDocument',
              {'uri': uri, if (pendingOnly) 'pendingOnly': true});

  /// Metadata only. Zero includes confirmed absence. An inaccessible document
  /// or a provider without a size is unknown.
  Future<int?> documentSize(String uri, String folderUri) async {
    if (usesLinuxStorage) {
      final file = await _LinuxStorage.document(uri, folderUri);
      return await file.exists() ? await file.length() : 0;
    }
    final size = await _channel.invokeMethod<Object?>(
        'documentSize', {'uri': uri, 'folderUri': folderUri});
    return size is int && size >= 0 ? size : null;
  }

  /// A provisional MediaStore receipt also returns false for an owned pending row.
  Future<bool> exportExists(String uri, String folderUri,
      {bool provisional = false}) async {
    if (usesLinuxStorage) return isDocumentPlayable(uri, folderUri: folderUri);
    final exists = await _channel.invokeMethod<bool>('exportExists', {
      'uri': uri,
      'folderUri': folderUri,
      if (provisional) 'provisional': true,
    });
    if (exists == null) throw PlatformException(code: 'DOWNLOAD_STORAGE');
    return exists;
  }

  /// Fingerprints the completed owned document, never a path supplied by media.
  Future<({int byteLength, String sha256})?> inspectDocument(
      String uri, String folderUri,
      {CancelToken? cancelToken}) async {
    if (usesLinuxStorage) {
      if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
      final file = await _LinuxStorage.document(uri, folderUri);
      if (!await file.exists() || await file.length() == 0) return null;
      final integrity = await localDownloadIntegrity(file.path);
      if (cancelToken?.isCancelled == true) throw cancelToken!.cancelError!;
      return integrity;
    }
    final arguments = {'uri': uri, 'folderUri': folderUri};
    final value = cancelToken == null
        ? await _channel.invokeMethod<Object?>('inspectDocument', arguments)
        : await _transfer<Object?>('inspectDocument', arguments, cancelToken);
    if (value is! Map ||
        value['byteLength'] is! int ||
        value['sha256'] is! String) {
      return null;
    }
    return (
      byteLength: value['byteLength'] as int,
      sha256: value['sha256'] as String
    );
  }
}
