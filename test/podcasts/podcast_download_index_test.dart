import 'dart:convert';
import 'dart:io';

import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_downloads.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

String _id(int index) => index.toRadixString(16).padLeft(64, '0');

class _Row extends PodcastEpisode {
  _Row(int index, {String mime = 'audio/mpeg'})
      : super(
            id: _id(index),
            title: 'Episode',
            mediaUrl: 'https://publisher.example/episode',
            mimeType: mime);

  int reads = 0;
  @override
  String get id {
    reads++;
    return super.id;
  }
}

void main() {
  test('episode rows check download membership without scanning the library',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final directory =
        await Directory.systemTemp.createTemp('videre-podcast-index');
    addTearDown(() => directory.delete(recursive: true));
    final downloads = PodcastDownloads.forProfile(database, database.profileId,
        documentsDirectory: () async => directory);
    addTearDown(downloads.dispose);
    Future<void> save(List<PodcastEpisode> episodes) async {
      final entries = [
        for (final episode in episodes)
          PodcastDownload(
                  feedId: _id(1001),
                  feedTitle: 'Show',
                  episode: episode,
                  bytes: 10)
              .toJson()
      ];
      await database.saveSetting(SettingsValue(podcastDownloadsSetting,
          jsonEncode({'version': 1, 'entries': entries})));
    }

    await save(List.generate(1000, _Row.new));
    final last = _Row(999);
    final absent = _Row(1000);
    expect(downloads.hasEpisode(last), isTrue);
    expect(downloads.hasEpisode(absent), isFalse);
    expect((last.reads, absent.reads), (1, 1));
    expect(downloads.entries.last.episode.id, _id(999));

    final video = _Row(999, mime: 'video/mp4');
    expect(downloads.hasEpisode(video), isFalse);
    await downloads.remove(last.id);
    expect(downloads.hasEpisode(last), isFalse);
    expect(downloads.entries, hasLength(999));
    expect(downloads.hasEpisode(_Row(998)), isTrue);

    await save([video]);
    expect(downloads.hasEpisode(last), isFalse);
    expect(downloads.hasEpisode(video), isTrue);
    expect(downloads.entries.single.episode.isVideo, isTrue);
    await database
        .saveSetting(SettingsValue(podcastDownloadsSetting, 'invalid'));
    expect(downloads.hasEpisode(video), isFalse);
    expect(downloads.entries, isEmpty);
  });
}
