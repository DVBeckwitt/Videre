import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/views/screens/app_logs.dart';
import 'package:clipious/utils/interfaces/db.dart';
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
    await tester.tap(find.text('Start measuring'));
    await tester.pumpAndSettle();
    expect(MusicStartupMeasurements.summary?.completed, 0);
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
}
