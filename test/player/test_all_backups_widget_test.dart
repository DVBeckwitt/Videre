import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/services/media_companion_probe.dart';
import 'package:clipious/settings/views/components/test_all_backups.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _primary = Server(id: 'primary', url: 'https://primary.example');
const _missing = Server(id: 'missing', url: 'https://missing.example');
const _restricted = Server(id: 'restricted', url: 'https://restricted.example');
const _invalid = Server(id: 'invalid', url: 'https://invalid.example');

class _ProbeService extends Service {
  final requests = <(String, String)>[];
  Completer<void>? hold;
  HttpRequestCancellation? request;

  @override
  Future<Video> getDownloadVideo(String videoId,
      {required BackendPlayback route,
      required void Function() checkCurrent}) async {
    checkCurrent();
    request = HttpRequestCancellation.current;
    requests.add((route.server.accountId, videoId));
    await hold?.future;
    checkCurrent();
    const privateDetail = 'https://unexpected.example/?session=private';
    throw switch (route.server.accountId) {
      'missing' => InvidiousServiceError(privateDetail,
          statusCode: 500, errorCode: 'This video is unavailable'),
      'restricted' => InvidiousServiceError(privateDetail, statusCode: 403),
      _ => const FormatException(privateDetail),
    };
  }
}

void main() {
  late _ProbeService api;
  late Service previous;

  setUp(() async {
    previous = service;
    service = api = _ProbeService();
    db = await SembastSqfDb.createInMemory();
    for (final account in [_primary, _missing, _restricted, _invalid]) {
      await db.upsertServer(account);
    }
    await db.useServer(_primary);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            backups: [_missing, _restricted, _invalid]
                .map(InstanceActivityPreferences.choiceId)));
  });

  tearDown(() async {
    service = previous;
    api.httpClient.close();
    await db.close();
  });

  testWidgets('unsaved choices cannot start a backup test', (tester) async {
    await _show(tester, enabled: false);
    expect(
        find.text('Save your changes before testing backups.'), findsOneWidget);
    await tester.tap(find.text('Test all backups'));
    await _settle(tester);
    expect(api.requests, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('a tap tests only saved backups and shows safe, timed results',
      (tester) async {
    await _show(tester);
    expect(api.requests, isEmpty);
    await tester.tap(find.text('Test all backups'));
    await _settle(tester);
    expect(api.requests, [
      ('missing', setupSampleVideoId),
      ('restricted', setupSampleVideoId),
      ('invalid', setupSampleVideoId),
    ]);
    for (final result in [
      'Sample recording unavailable',
      'Access required',
      'Couldn’t load sample details'
    ]) {
      expect(
          find.textContaining(RegExp('$result.*' r'\d+ ms')), findsOneWidget);
    }
    expect(find.textContaining('unexpected.example'), findsNothing);
    expect(find.textContaining(setupSampleVideoId), findsNothing);
    expect(find.textContaining('primary.example'), findsNothing);
  });

  testWidgets('cancelling aborts the active request and skips later backups',
      (tester) async {
    api.hold = Completer<void>();
    await _show(tester);
    await tester.tap(find.text('Test all backups'));
    await _settle(tester);
    expect(api.requests, [('missing', setupSampleVideoId)]);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(api.request?.isCancelled, isTrue);
    api.hold!.complete();
    await _settle(tester);
    expect(api.requests, [('missing', setupSampleVideoId)]);
    expect(find.textContaining('Sample recording unavailable'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('removed backups disappear while the test is running',
      (tester) async {
    api.hold = Completer<void>();
    await _show(tester);
    await tester.tap(find.text('Test all backups'));
    await _settle(tester);
    expect(find.textContaining('missing.example'), findsOneWidget);
    await tester.runAsync(() => InstanceActivityPreferences.save(
        db, InstanceActivity.music, InstanceActivityPreference()));
    expect(api.request?.isCancelled, isTrue);
    api.hold!.complete();
    await _settle(tester);
    expect(api.requests, [('missing', setupSampleVideoId)]);
    expect(find.textContaining('missing.example'), findsNothing);
    expect(find.text('Settings or access changed. Run the test again.'),
        findsOneWidget);
  });
}

Future<void> _show(WidgetTester tester, {bool enabled = true}) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
        body:
            TestAllBackups(activity: InstanceActivity.music, enabled: enabled)),
  ));
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var attempt = 0; attempt < 8; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}
