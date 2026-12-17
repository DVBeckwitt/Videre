import 'dart:async';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/recommendations/subscription_revision.dart';
import 'package:clipious/recommendations/views/recommendation_settings.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late SembastSqfDb database;

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    globals.db = database;
  });

  tearDown(() async {
    RecommendationService.forgetProfile(database, database.profileId);
    await RecommendationService.flushPending();
    await database.close();
  });

  Future<void> show(WidgetTester tester, {double textScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!),
      home: Scaffold(
          body: Builder(
              builder: (context) => TextButton(
                  onPressed: () => showRecommendationSettings(context),
                  child: const Text('Open taste')))),
    ));
    await tester.tap(find.text('Open taste'));
    await tester.pumpAndSettle();
  }

  testWidgets('learning switches are separate and durable', (tester) async {
    await show(tester);
    await tester.ensureVisible(
        find.byKey(const ValueKey('recommendation-learning-music')));
    await tester
        .tap(find.byKey(const ValueKey('recommendation-learning-music')));
    await tester.pumpAndSettle();
    final service =
        RecommendationService.forProfile(database, database.profileId);
    expect(service.learningEnabled(RecommendationDomain.video), isTrue);
    expect(service.learningEnabled(RecommendationDomain.music), isFalse);
    expect(find.text('Learning paused'), findsOneWidget);
  });

  testWidgets('Music discovery variety is opt-in and persists across dialogs',
      (tester) async {
    await show(tester);
    final entry = find.byKey(const ValueKey('recommendation-music-variety'));
    Future<void> openVariety() async {
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
    }

    await openVariety();
    expect(find.text('Familiar artists'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Balanced mix'), findsOneWidget);
    await openVariety();
    await tester.tap(find.text('New artists'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open taste'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(entry);
    expect(find.descendant(of: entry, matching: find.text('New artists')),
        findsOneWidget);
    expect(
        database
            .getSettings(recommendationSettingName(RecommendationDomain.video)),
        isNull);
  });

  Future<void> openInterests(WidgetTester tester, String domain) async {
    final entry = find.byKey(ValueKey('recommendation-interests-$domain'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  for (final resetFirst in [true, false]) {
    testWidgets(
        'queued ${resetFirst ? 'reset then pause' : 'pause then reset'} '
        'clears interests and pauses learning after reopening settings',
        (tester) async {
      const domain = RecommendationDomain.video;
      final service =
          RecommendationService.forProfile(database, database.profileId);
      const channel = MethodChannel('videre/recommendations');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final held = Completer<Object?>();
      var entered = false;
      messenger.setMockMethodCallHandler(channel, (_) {
        entered = true;
        return held.future;
      });
      addTearDown(() {
        if (!held.isCompleted) held.complete({'ranked': []});
        messenger.setMockMethodCallHandler(channel, null);
      });
      await tester.runAsync(() =>
          service.setInterests(domain, explicitInterests: ['private-keyword']));
      await show(tester);
      final rank = service.rankVideos([], subscriptionChannels: const {});
      await tester.pump();
      expect(entered, isTrue);

      Future<void> changeLearning({required bool reset}) async {
        if (reset) {
          await tester
              .tap(find.byKey(const ValueKey('recommendation-reset-video')));
          await tester.pumpAndSettle();
          await tester.tap(
              find.widgetWithText(FilledButton, 'Reset learned preferences'));
        } else {
          await tester
              .tap(find.byKey(const ValueKey('recommendation-learning-video')));
        }
        await tester.pump();
      }

      await changeLearning(reset: resetFirst);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(service.canDiscoverInterests(domain), isFalse);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open taste'));
      await tester.pumpAndSettle();
      await changeLearning(reset: !resetFirst);
      expect(service.canDiscoverInterests(domain), isFalse);
      held.complete({'ranked': []});
      await tester.pumpAndSettle();
      await rank;

      expect(find.text('Learning paused'), findsOneWidget);
      await openInterests(tester, 'video');
      final editor = tester.widget<TextField>(find.byType(TextField));
      expect(editor.controller!.text, isEmpty);
      expect(service.learningEnabled(domain), isFalse);
    });
  }

  testWidgets('edit and clear interests independently for video and music',
      (tester) async {
    await show(tester);
    final service =
        RecommendationService.forProfile(database, database.profileId);
    const video = RecommendationDomain.video;
    const music = RecommendationDomain.music;
    await openInterests(tester, 'video');
    await tester.enterText(find.byType(TextField),
        'Backyard astronomy\nBird photography\nbird photography');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(service.explicitInterests(video),
        ['Backyard astronomy', 'Bird photography']);
    await openInterests(tester, 'music');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    await tester.enterText(find.byType(TextField), 'Jazz piano');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await openInterests(tester, 'video');
    await tester.tap(find.byTooltip('Clear Your keywords'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(service.explicitInterests(video), hasLength(2));
    await openInterests(tester, 'video');
    await tester.tap(find.byTooltip('Clear Your keywords'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(service.explicitInterests(video), isEmpty);
    expect(service.explicitInterests(music), ['Jazz piano']);
  });

  testWidgets(
      'preview subscription topics alongside manual keywords and edit before saving',
      (tester) async {
    await tester.runAsync(() async {
      await database.addOfflineSubscription(OfflineSubscription(
          channelId: 'UCabcdefghijklmnopqrstuv', channelName: 'Garden Studio'));
    });
    await show(tester);
    await openInterests(tester, 'video');
    final service =
        RecommendationService.forProfile(database, database.profileId);
    const video = RecommendationDomain.video;
    await tester.enterText(find.byType(TextField), 'Photography');
    await tester.tap(find.text('Use my subscriptions'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        contains('Garden Studio'));
    expect(service.subscriptionInterests(video), isEmpty);
    await tester.enterText(find.byType(TextField).last, 'Garden design');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(service.explicitInterests(video), ['Photography']);
    expect(service.subscriptionInterests(video), ['Garden design']);
  });

  testWidgets('a fresh import after a follow change replaces the old preview',
      (tester) async {
    const oldChannel = 'UCabcdefghijklmnopqrstuv';
    await tester.runAsync(() => database.addOfflineSubscription(
        OfflineSubscription(channelId: oldChannel, channelName: 'Old follow')));
    await show(tester);
    await openInterests(tester, 'video');
    await tester.enterText(find.byType(TextField), 'Personal topic');
    final importButton = find.text('Use my subscriptions');
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'Old follow');
    await tester.runAsync(() async {
      await database.deleteOfflineSubscription(oldChannel);
      await database.addOfflineSubscription(OfflineSubscription(
          channelId: 'UCabcdefghijklmnopqrstuw', channelName: 'New follow'));
      recommendationSubscriptionRevision.value++;
    });
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'New follow');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final service =
        RecommendationService.forProfile(database, database.profileId);
    expect(service.subscriptionInterests(RecommendationDomain.video),
        ['New follow']);
    expect(service.explicitInterests(RecommendationDomain.video),
        ['Personal topic']);
  });

  testWidgets('reset is explicit and preserves the other mode', (tester) async {
    // Sembast may yield through a timer during writes. Seed outside the
    // widget's fake clock, which is not pumped until the UI is mounted below.
    await tester.runAsync(() async {
      for (final domain in RecommendationDomain.values) {
        await database.saveSetting(SettingsValue(
            recommendationSettingName(domain),
            RecommendationSnapshot(state: {
              'schemaVersion': 1,
              'domain': domain.name,
              if (domain == RecommendationDomain.video)
                'totalInteractions': 3
              else
                'totalPlays': 4,
            }).encode()));
      }
    });
    await show(tester);
    await tester.tap(find.byKey(const ValueKey('recommendation-reset-video')));
    await tester.pumpAndSettle();
    expect(find.text('Reset preferences?'), findsOneWidget);
    await tester
        .tap(find.widgetWithText(FilledButton, 'Reset learned preferences'));
    await tester.pumpAndSettle();
    final video = RecommendationSnapshot.tryParse(database
        .getSettings(recommendationSettingName(RecommendationDomain.video))!
        .value)!;
    final music = RecommendationSnapshot.tryParse(database
        .getSettings(recommendationSettingName(RecommendationDomain.music))!
        .value)!;
    expect(video.state, isEmpty);
    expect(music.state['totalPlays'], 4);
  });

  testWidgets('settings stay scrollable on a narrow large-text phone',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester, textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(
        find.byKey(const ValueKey('recommendation-reset-music')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Close'), findsOneWidget);
  });

  testWidgets('unblocking a creator leaves the other blocks and mode intact',
      (tester) async {
    const first = 'UCabcdefghijklmnopqrstuv';
    const second = 'UCabcdefghijklmnopqrstuw';
    const artist = 'uploader:UCzyxwvutsrqponmlkjihgfe';
    await tester.runAsync(() async {
      await database.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.video),
        const RecommendationSnapshot(blockedCreators: {first, second}).encode(),
      ));
      await database.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.music),
        const RecommendationSnapshot(blockedCreators: {artist}).encode(),
      ));
    });
    const channel = MethodChannel('videre/recommendations');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel, (call) async => {'state': (call.arguments as Map)['state']});
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    await show(tester);
    final videoBlocks =
        find.byKey(const ValueKey('recommendation-blocked-video'));
    await tester.ensureVisible(videoBlocks);
    await tester.tap(videoBlocks);
    await tester.pumpAndSettle();

    final firstAction =
        find.byKey(const ValueKey('recommendation-unblock-video-$first'));
    final secondAction =
        find.byKey(const ValueKey('recommendation-unblock-video-$second'));
    expect(firstAction, findsOneWidget);
    expect(secondAction, findsOneWidget);
    expect(find.byKey(const ValueKey('recommendation-unblock-music-$artist')),
        findsNothing);

    await tester.tap(firstAction);
    await tester.pumpAndSettle();
    expect(firstAction, findsNothing);
    expect(secondAction, findsOneWidget);
    final service =
        RecommendationService.forProfile(database, database.profileId);
    expect(
        service.blockedCreators(RecommendationDomain.video).single.key, second);
    expect(
        service.blockedCreators(RecommendationDomain.music).single.key, artist);
  });
}
