import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/music/services/music_saved_source.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _primary = Server(id: 'music', url: 'https://music.example', inUse: true);
const _backup = Server(id: 'download', url: 'https://download.example');
const _song = Video(
  videoId: 'SavedSong01',
  queueEntryId: 'SavedSong01#2',
  isListed: true,
  lengthSeconds: 180,
  musicMetadata: MusicMetadata(title: 'Online title', artist: 'Artist'),
);
const _uri = 'content://media/external/audio/media/25';
const _storage = MethodChannel('videre/download_storage');

AdaptiveFormat _audio({bool defaultTrack = true}) => AdaptiveFormat(
    null,
    '128000',
    null,
    '${_backup.url}/audio?itag=251',
    '251',
    'audio/webm',
    '10000',
    '1700000000000',
    'RECTANGULAR',
    'webm',
    'opus',
    null,
    null,
    audioTrack: AudioTrack(
        id: 'en.1', displayName: 'English', audioIsDefault: defaultTrack));

DownloadedVideo _download({bool defaultTrack = true}) {
  final audio = _audio(defaultTrack: defaultTrack);
  return DownloadedVideo(
    videoId: _song.videoId,
    title: 'Download title',
    musicMetadata:
        const MusicMetadata(title: 'Download title', artist: 'Saved artist'),
    lengthSeconds: 180,
    accountId: _backup.accountId,
    audioOnly: true,
    quality: 'audio',
    container: DownloadContainer.webm,
    downloadComplete: true,
    folderUri: 'content://media/external/audio/media',
    storageUri: _uri,
    playbackProvenance: DownloadPlaybackProvenance.create(
      video: _song.copyWith(adaptiveFormats: [audio]),
      server: _backup,
      audioOnly: true,
      container: DownloadContainer.webm,
      audio: audio,
      byteLength: 10000,
      sha256: 'b' * 64,
    )!,
  );
}

class _Library extends Fake implements IDbClient {
  DownloadedVideo? file = _download();
  final accounts = {_primary.accountId: _primary, _backup.accountId: _backup};

  @override
  String profileId = _primary.profileId;

  @override
  Server? getAccount(String accountId) => accounts[accountId];

  @override
  Future<void> upsertServer(Server server) =>
      throw UnsupportedError('The fixture uses fixed servers');

  @override
  IDbClient forProfile(String id) => this;

  @override
  DownloadedVideo? getDownloadByVideoId(String videoId) =>
      videoId == file?.videoId ? file : null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Library database;
  late String descriptor;
  late String digest;
  late int size;
  late bool active;
  late List<String?> checks;
  VoidCallback? duringProbe;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    database = _Library();
    descriptor = 'a' * 64;
    digest = 'b' * 64;
    size = 10000;
    checks = [];
    active = true;
    duringProbe = null;
    messenger.setMockMethodCallHandler(_storage, (call) async {
      expect(call.method, 'probeMusicFiles');
      final file = (call.arguments['files'] as List).single as Map;
      final expected = file['expectedSha256'] as String?;
      checks.add(expected);
      duringProbe?.call();
      if (expected != null && expected != digest) return {};
      return {
        _song.videoId: {'identity': descriptor, 'byteLength': size}
      };
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_storage, null);
  });

  Future<Video?> prepare([Video video = _song]) => prepareSavedMusicSource(
      database: database,
      video: video,
      primary: _primary,
      isCurrent: () => active);

  test('same public song from a backup retains the online queue and labels',
      () async {
    expect(
        await prepareDownloadedPlaybackVideo(
            database: database,
            video: _song,
            server: _primary,
            audioOnly: true,
            isCurrent: () => true),
        isNull);
    final saved = (await prepare())!;
    expect(saved.playbackSourceId, isA<SavedMusicFile>());
    expect(saved.queueEntryId, _song.queueEntryId);
    expect(saved.musicMetadata, _song.musicMetadata);
    expect(saved.playbackConnection?.server, _primary);
    expect(saved.downloadPlaybackOnly, isTrue);
    expect(saved.explicitMusicDownload, isNull);
    expect(admittedMusicDownload(saved), isNull);
    expect(await resolveSavedMusicFile(saved, database), Uri.parse(_uri));
    expect(
        await resolveSavedMusicFile(saved, database, verifyCompletion: false),
        Uri.parse(_uri));
    expect(checks, [null, digest, null]);
  });

  test('only public catalog songs without an existing source are eligible',
      () async {
    for (final entry in [
      _song.copyWith(isListed: null),
      _song.copyWith(isListed: false),
      _song.copyWith(title: Video.privatePlaceholderTitle),
      _song.copyWith(paid: true),
      _song.copyWith(liveNow: true),
      _song.copyWith(isUpcoming: true),
      _song.copyWith(musicMetadata: null),
      _song.copyWith(explicitMusicDownload: 'pinned'),
      _song.copyWith(playbackSourceId: Object()),
      _song.copyWith(adaptiveFormats: [_audio(defaultTrack: false)]),
      _song.copyWith(lengthSeconds: 135),
    ]) {
      expect(await prepare(entry), isNull);
    }
    expect(checks, isEmpty);
  });

  test('a default track proof, unedited recording and live owner are required',
      () async {
    final file = database.file!;
    for (final bad in [
      file.copyWith(playbackProvenance: null),
      file.copyWith(sponsorEditSignature: 'edited'),
      file.copyWith(accountId: _primary.accountId),
      file.copyWith(profileId: 'another'),
      file.copyWith(downloadFailed: true),
      file.copyWith(authenticationRequired: true),
      file.copyWith(audioTrackId: 'es.2'),
      _download(defaultTrack: false),
    ]) {
      database.file = bad;
      expect(await prepare(), isNull);
    }
    database.file = file;
    expect(
        await prepareSavedMusicSource(
            database: database,
            video: _song,
            primary: _primary.copyWith(url: _backup.url),
            isCurrent: () => true),
        isNull);
    database.accounts[_backup.accountId] =
        _backup.copyWith(url: 'https://other.example');
    expect(await prepare(), isNull);
    database.accounts.remove(_backup.accountId);
    expect(await prepare(), isNull);
    expect(checks, isEmpty);
  });

  test('first open verifies bytes even for a speculative decoder', () async {
    final saved = (await prepare())!;
    digest = 'c' * 64;
    expect(
        await resolveSavedMusicFile(saved, database, verifyCompletion: false),
        isNull);
    expect(checks.last, 'b' * 64);
    digest = 'b' * 64;
    size++;
    expect(await resolveSavedMusicFile(saved, database), isNull);
    size--;
    descriptor = 'd' * 64;
    expect(await resolveSavedMusicFile(saved, database), isNull);
  });

  test('selection and decoder discard outdated files after asynchronous probes',
      () async {
    duringProbe = () => active = false;
    expect(await prepare(), isNull);
    active = true;
    duringProbe = null;
    final saved = (await prepare())!;
    duringProbe = () => database.file =
        database.file!.copyWith(storageUri: 'content://other/file');
    expect(await resolveSavedMusicFile(saved, database), isNull);
  });

  test('a removed owner or switched playback profile invalidates the marker',
      () async {
    final saved = (await prepare())!;
    database.accounts[_primary.accountId] = _primary.copyWith(inUse: false);
    expect(await resolveSavedMusicFile(saved, database), isNull);
    database.accounts[_primary.accountId] = _primary;
    database.accounts.remove(_backup.accountId);
    expect(await resolveSavedMusicFile(saved, database), isNull);
    database.accounts[_backup.accountId] = _backup;
    database.profileId = 'other';
    expect(await resolveSavedMusicFile(saved, database), isNull);
    expect(checks, [null]);
  });
}
