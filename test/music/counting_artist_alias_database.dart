import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast.dart' show Database;

class CountingArtistAliasDatabase extends Fake implements SembastSqfDb {
  CountingArtistAliasDatabase(SembastSqfDb database)
      : owner = database.forProfile(database.profileId);

  final SembastSqfDb owner;
  int aliasReads = 0;

  @override
  Database get db => owner.db;

  @override
  Future<Server> getCurrentlySelectedServer() =>
      owner.getCurrentlySelectedServer();

  @override
  Progress getVideoPlaybackProgress(String videoId) =>
      owner.getVideoPlaybackProgress(videoId);

  @override
  double getVideoProgress(String videoId) => owner.getVideoProgress(videoId);

  @override
  Future<void> upsertServer(Server server) async => owner.upsertServer(server);

  @override
  Future<void> insertLogs(AppLog log) => owner.insertLogs(log);

  @override
  String get profileId => owner.profileId;

  @override
  SembastSqfDb forProfile(String id) =>
      id == profileId ? this : owner.forProfile(id);

  @override
  SettingsValue? getSettings(String name) {
    if (name == musicArtistAliasesSettingName) aliasReads++;
    return owner.getSettings(name);
  }
}
