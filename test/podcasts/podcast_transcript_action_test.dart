import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_transcript_service.dart';
import 'package:clipious/podcasts/views/podcast_transcript_action.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

PodcastEpisode episode(String id, {bool video = false}) => PodcastEpisode(
      id: id,
      title: id,
      mediaUrl: 'https://publisher.example/episodes/$id',
      mimeType: video ? 'video/mp4' : 'audio/mpeg',
      transcripts: [
        PodcastTranscriptSource(
          url: Uri.parse('https://publisher.example/transcripts/$id'),
          mimeType: 'text/plain',
        ),
      ],
    );

class _TranscriptService extends PodcastTranscriptService {
  final Future<String?> Function(PodcastEpisode) loadText;

  _TranscriptService(this.loadText);

  @override
  Future<String?> load(PodcastEpisode episode,
          {String? languageCode, bool Function()? isCurrent}) =>
      loadText(episode);
}

void main() {
  final copied = <String>[];

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    copied.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await db.close();
  });

  Future<void> show(WidgetTester tester, List<Widget> actions) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Column(children: actions)),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('explicit copy fetches text and reports that it was copied',
      (tester) async {
    final visited = <String>[];
    final service = _TranscriptService((episode) async {
      visited.add(episode.transcripts.single.url.path);
      return 'First paragraph.\n\nSecond paragraph.';
    });
    await show(tester, [
      PodcastTranscriptAction(episode: episode('audio'), service: service),
    ]);
    expect(visited, isEmpty);
    expect(copied, isEmpty);

    await tester.tap(find.byTooltip('Copy transcript'));
    await tester.pumpAndSettle();

    expect(visited, ['/transcripts/audio']);
    expect(copied, ['First paragraph.\n\nSecond paragraph.']);
    expect(find.text('Transcript copied'), findsOneWidget);
  });

  testWidgets('a slower earlier copy cannot overwrite the latest transcript',
      (tester) async {
    final older = Completer<String?>();
    final service = _TranscriptService((episode) => episode.id == 'older'
        ? older.future
        : Future.value('The latest transcript'));
    await show(tester, [
      PodcastTranscriptAction(episode: episode('older'), service: service),
      PodcastTranscriptAction(
          episode: episode('latest', video: true), service: service),
    ]);
    await tester.tap(find.byTooltip('Copy transcript').first);
    await tester.pump();
    expect(find.byTooltip('Loading transcript…'), findsOneWidget);
    await tester.tap(find.byTooltip('Copy transcript'));
    await tester.pump();

    older.complete('Do not copy the older transcript');
    await tester.pumpAndSettle();
    expect(copied, ['The latest transcript']);
  });

  testWidgets('replacing the selected episode retires its pending transcript',
      (tester) async {
    final older = Completer<String?>();
    final service = _TranscriptService((_) => older.future);
    await show(tester, [
      PodcastTranscriptAction(
          episode: episode('older'), showLabel: true, service: service),
    ]);
    await tester.tap(find.text('Copy transcript'));
    await tester.pump();

    await show(tester, [
      PodcastTranscriptAction(
          episode: episode('replacement'), showLabel: true, service: service),
    ]);
    older.complete('Old episode');
    await tester.pumpAndSettle();

    expect(copied, isEmpty);
    expect(find.text('Copy transcript'), findsOneWidget);
  });

  testWidgets('switching profiles retires a delayed clipboard write',
      (tester) async {
    final pending = Completer<String?>();
    final profile =
        (await tester.runAsync(() => db.createProfile('Another person')))!.id;
    await show(tester, [
      PodcastTranscriptAction(
          episode: episode('audio'),
          service: _TranscriptService((_) => pending.future)),
    ]);
    await tester.tap(find.byTooltip('Copy transcript'));
    await tester.pump();

    await tester.runAsync(() => db.useProfile(profile));
    pending.complete('Do not copy across profiles');
    await tester.pumpAndSettle();

    expect(copied, isEmpty);
    expect(find.text('Transcript copied'), findsNothing);
  });
}
