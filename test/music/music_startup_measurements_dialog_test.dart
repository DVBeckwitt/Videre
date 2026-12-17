import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/views/screens/app_logs.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _LogStore extends Fake implements IDbClient {
  @override
  Future<void> upsertServer(Server server) =>
      throw UnsupportedError('Read-only fixture');

  @override
  Future<void> insertLogs(AppLog log) =>
      throw UnsupportedError('Read-only fixture');

  @override
  String get profileId => 'test';

  @override
  bool musicHistoryRecordingPaused = false;

  @override
  List<AppLog> getAppLogs() => [];
}

void main() {
  testWidgets('Application Logs can start, view, and clear measurements',
      (tester) async {
    db = _LogStore();
    addTearDown(MusicStartupMeasurements.stop);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AppLogsScreen(),
    ));

    Future<void> openMeasurements() async {
      await tester.tap(find.byTooltip('Music startup measurements'));
      await tester.pumpAndSettle();
    }

    await openMeasurements();
    expect(MusicStartupMeasurements.summary, isNull);
    expect(find.text('Music instance cooldowns at last check'), findsNothing);
    await tester.tap(find.text('Start measuring'));
    await tester.pumpAndSettle();
    expect(MusicStartupMeasurements.summary?.completed, 0);
    expect(find.text('No confirmed backup starts yet.'), findsOne);
    expect(find.text('Cooldown information unavailable'), findsOne);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    final trace = MusicPlaybackTrace();
    MusicPlaybackTrace.event(MusicPlaybackStage.ready, trace: trace);
    trace.finish(MusicPlaybackOutcome.played);
    await openMeasurements();
    expect(find.textContaining('First decoder ready · 1 sample'), findsOne);
    expect(find.textContaining('First playback progress · 1 sample'), findsOne);
    expect(
        find.textContaining(
            RegExp(r'Average \d+ ms · Median \d+ ms · P95 \d+ ms')),
        findsNWidgets(3));
    expect(find.textContaining('Standby source'), findsNothing);
    await tester.tap(find.text('Stop and clear'));
    await tester.pumpAndSettle();
    expect(MusicStartupMeasurements.summary, isNull);
    expect(find.text('Start measuring'), findsOne);
  });

  testWidgets('shows only safe rescue labels and current Music cooldowns',
      (tester) async {
    final previous = service;
    var now = DateTime.utc(2026);
    service = Service(now: () => now);
    addTearDown(() {
      MusicStartupMeasurements.stop();
      service.httpClient.close();
      service = previous;
    });
    const primary = Server(url: 'https://first.example');
    const backup = Server(
        url: 'https://hidden.example', id: 'private-id', name: 'private name');
    const other = Server(url: 'https://other.example');
    final plan = await tester.runAsync(() async {
      db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      for (final server in [primary, backup, other]) {
        await db.upsertServer(server);
      }
      await db.useServer(primary);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              backups: [InstanceActivityPreferences.choiceId(backup)]));
      return ActivityInstanceRoute.resolve(db, InstanceActivity.music,
          publicContent: true);
    });
    expect(plan, isNotNull);
    service.rememberMusicMediaCooldown(
        backup, const Duration(milliseconds: 4100));
    service.rememberMusicMediaCooldown(other, const Duration(seconds: 30));
    expect(await MusicStartupMeasurements.cooldowns(), isNull);
    expect(MusicStartupMeasurements.start(), isTrue);
    final route =
        BackendPlayback(primary, activityRoute: plan).nextInstance(backup);
    final trace = MusicPlaybackTrace();
    MusicPlaybackTrace.event(MusicPlaybackStage.httpResponse,
        trace: trace, status: 429);
    trace.finish(MusicPlaybackOutcome.played, confirmedRoute: route);
    final failed = MusicPlaybackTrace();
    MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
        trace: failed, failure: MusicPlaybackFault.missingRecording);
    failed.finish(MusicPlaybackOutcome.failed);

    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AppLogsScreen(),
    ));
    await tester.tap(find.byTooltip('Music startup measurements'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Backup 1 · 1 sample'), findsOne);
    expect(find.text('Recording unavailable · 1'), findsOne);
    expect(find.text('Attempts that encountered a cooldown · 1'), findsOne);
    expect(find.text('Backup 1 · 5 s remaining'), findsOne);
    expect(find.textContaining('s remaining'), findsOne);
    expect(find.textContaining('private'), findsNothing);
    expect(find.textContaining('.example'), findsNothing);

    now = now.add(const Duration(seconds: 6));
    final refresh = find.byIcon(Icons.refresh);
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('No active cooldowns'), findsOne);
    final pending = MusicStartupMeasurements.cooldowns();
    MusicStartupMeasurements.stop();
    expect(await pending, isNull);
  });
}
