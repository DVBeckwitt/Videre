import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _first = Server(id: 'a', url: 'https://a.example', name: 'A');
const _duplicateOfFirst =
    Server(id: 'aa', url: 'https://a.example/other', name: 'Another A');
const _second = Server(id: 'b', url: 'https://b.example', name: 'B');
const _duplicateOfSecond =
    Server(id: 'bb', url: 'https://b.example/other', name: 'Another B');
const _third = Server(id: 'c', url: 'https://c.example', name: 'C');

void main() {
  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    for (final account in [_first, _duplicateOfFirst, _second, _third]) {
      await db.upsertServer(account);
    }
    await db.useServer(_first);
  });

  tearDown(() => db.close());

  testWidgets(
      'sharing address is validated, saved per profile, and can be cleared',
      (tester) async {
    await _open(tester);
    await _tap(tester, 'Sharing instance');
    await tester.enterText(
        find.byType(TextFormField), 'https://public.example/watch?v=example');
    await _tap(tester, 'Save');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(db.getSettings(sharingInstanceUrlSettingName), isNull);
    await tester.enterText(
        find.byType(TextFormField), ' public.example:7443/view/ ');
    await _tap(tester, 'Save');
    expect(find.byType(AlertDialog), findsNothing);
    const normalized = 'https://public.example:7443/view';
    expect(find.text(normalized), findsOneWidget);
    expect(db.getSettings(sharingInstanceUrlSettingName)?.value, normalized);
    expect((await tester.runAsync(db.getCurrentlySelectedServer))!.accountId,
        _first.accountId);
    final other = (await tester.runAsync(() => db.createProfile('Other')))!;
    expect(db.forProfile(other.id).getSettings(sharingInstanceUrlSettingName),
        isNull);

    await tester.pageBack();
    await _settle(tester);
    await _tap(tester, 'Open settings');
    await _tap(tester, 'Sharing instance');
    expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        normalized);
    await tester.enterText(find.byType(TextFormField), '');
    await _tap(tester, 'Save');
    expect(find.text('Use current instance'), findsOneWidget);
    expect(db.getSettings(sharingInstanceUrlSettingName), isNull);
  });

  testWidgets('dashboard shows read-through choices and leaves them unwritten',
      (tester) async {
    await tester.runAsync(() => PlaybackInstanceFallback.save(db, 'b'));
    for (var opening = 0; opening < 2; opening++) {
      if (opening == 0) {
        await _open(tester);
      } else {
        await _tap(tester, 'Open settings');
      }
      expect(find.text('Default'), findsOneWidget);
      expect(
          find.text('Currently using A · https://a.example'), findsOneWidget);
      expect(
          find.text(
              'A · https://a.example first · B · https://b.example as backup'),
          findsNWidgets(2));
      expect(find.text('A · https://a.example first · No backups'),
          findsOneWidget);
      expect(find.text('Manage saved accounts'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _settle(tester);
    }
    expect(
      db.getAllSettings().where(
          (setting) => setting.name.startsWith('instanceActivityPreference.')),
      isEmpty,
    );
  });

  testWidgets('Downloads filters duplicate origins and saves the dragged order',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(_duplicateOfSecond);
      await PlaybackInstanceFallback.save(db, 'b');
    });
    await _open(tester);
    await _tap(tester, 'Downloads');
    expect(find.text('Use current instance (A · https://a.example)'),
        findsOneWidget);
    expect(find.textContaining('up to three attempts'), findsOneWidget);
    await _tap(tester, 'First choice');
    await _tap(tester, 'B · https://b.example');
    await _tap(tester, 'Add backup');
    expect(find.text('Another B · https://b.example'), findsNothing);
    expect(find.text('Best saved instance'), findsNothing);
    expect(find.text('Try multiple saved instances'), findsNothing);
    await _tap(tester, 'A · https://a.example');
    await _tap(tester, 'Add backup');
    expect(find.text('Another A · https://a.example'), findsNothing);
    await _tap(tester, 'C · https://c.example');

    final handles = find.byIcon(Icons.drag_handle);
    final destination = tester.getCenter(handles.first) + const Offset(0, 2);
    final drag = await tester.startGesture(tester.getCenter(handles.last));
    await drag.moveBy(const Offset(0, -30));
    await tester.pump();
    await drag.moveTo(destination);
    await tester.pump(const Duration(milliseconds: 250));
    await drag.up();
    await _settle(tester);
    expect(find.text('C · https://c.example moved to position 1 of 2.'),
        findsOneWidget);

    await _tap(tester, 'Save');
    expect(find.text('Instances'), findsOneWidget);
    final downloads =
        InstanceActivityPreferences.preference(db, InstanceActivity.downloads);
    expect(
        downloads.primaryChoice, InstanceActivityPreferences.choiceId(_second));
    expect(downloads.backups, [
      InstanceActivityPreferences.choiceId(_third),
      InstanceActivityPreferences.choiceId(_first),
    ]);
    for (final activity in [InstanceActivity.video, InstanceActivity.music]) {
      final pref = InstanceActivityPreferences.preference(db, activity);
      expect(pref.primaryChoice, isNull);
      expect(pref.backups, ['b']);
    }
    expect((await tester.runAsync(db.getCurrentlySelectedServer))!.accountId,
        _first.accountId);
  });

  testWidgets(
      'remote menu moves an item and Back asks before discarding its order',
      (tester) async {
    await tester.runAsync(() => InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(backups: ['b', 'c']),
        ));
    await _open(tester, television: true, activity: InstanceActivity.video);
    expect(find.byIcon(Icons.drag_handle), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await _settle(tester);
    expect(find.text('Backup actions'), findsOneWidget);
    expect(find.text('Move down'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await _settle(tester);

    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      final message = find
          .bySemanticsLabel('B · https://b.example moved to position 2 of 2.');
      expect(
          tester.getSemantics(message), containsSemantics(isLiveRegion: true));
    } finally {
      semantics.dispose();
    }
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('Save your changes?'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await _settle(tester);
    expect(find.text('Open settings'), findsOneWidget);
    expect(
      InstanceActivityPreferences.preference(db, InstanceActivity.video)
          .backups,
      [
        InstanceActivityPreferences.choiceId(_second),
        InstanceActivityPreferences.choiceId(_third)
      ],
    );
  });

  testWidgets('Music preserves the draft on Back and saves from the prompt',
      (tester) async {
    await _open(tester, activity: InstanceActivity.music);
    await _tap(tester, 'First choice');
    await _tap(tester, 'B · https://b.example');
    await tester.pageBack();
    await _settle(tester);
    await _tap(tester, 'Keep editing');
    expect(find.text('B · https://b.example'), findsOneWidget);
    expect(
        InstanceActivityPreferences.preference(db, InstanceActivity.music)
            .primaryChoice,
        isNull);
    await _tap(tester, 'First choice');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('Save your changes?'), findsNothing);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('Save your changes?'), findsOneWidget);
    await _tap(tester, 'Save');
    expect(find.text('Open settings'), findsOneWidget);
    await _tap(tester, 'Open settings');
    expect(find.text('B · https://b.example'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('Open settings'), findsOneWidget);
  });

  testWidgets('multiple ranked backups are opt-in and replaceable per activity',
      (tester) async {
    const label = 'Try multiple saved instances';
    const activity = InstanceActivity.music;
    await _open(tester, activity: activity);
    await _tap(tester, 'Add backup');
    expect(find.text('Best saved instance'), findsOneWidget);
    await _tap(tester, label);
    expect(find.textContaining('receives the recording ID'), findsOneWidget);
    expect(
        InstanceActivityPreferences.preference(db, activity).backups, isEmpty);
    await _tap(tester, 'Save');
    expect(InstanceActivityPreferences.preference(db, activity).backups,
        [InstanceActivityPreferences.rankedSaved]);
    expect(
        InstanceActivityPreferences.preference(db, InstanceActivity.video)
            .backups,
        isEmpty);
    await _tap(tester, 'Open settings');
    await _tap(tester, label);
    await _tap(tester, 'Replace backup');
    await _tap(tester, 'B · https://b.example');
    await _tap(tester, 'Save');
    expect(InstanceActivityPreferences.preference(db, activity).backups,
        [InstanceActivityPreferences.choiceId(_second)]);
  });

  testWidgets('a revoked shared backup stays visible and can be replaced',
      (tester) async {
    final other = (await tester.runAsync(() async {
      final profile = await db.createProfile('Other person');
      final owner = db.forProfile(profile.id);
      final shared = Server(
          profileId: profile.id,
          id: 'shared',
          url: 'https://shared.example',
          name: 'Share');
      await owner.upsertServer(shared);
      await PlaybackInstanceFallback.saveSharing(owner, true);
      await PlaybackInstanceFallback.save(
          db, InstanceActivityPreferences.choiceId(shared));
      return owner;
    }))!;
    const sharedName = 'Other person · Share · https://shared.example';
    await _open(tester, activity: InstanceActivity.video);
    expect(find.text(sharedName), findsOneWidget);
    await tester
        .runAsync(() => PlaybackInstanceFallback.saveSharing(other, false));
    await _settle(tester);
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.text(sharedName), findsNothing);
    await _tap(tester, 'Unavailable');
    await _tap(tester, 'Replace backup');
    expect(find.text(sharedName), findsNothing);
    expect(find.text('Best saved instance'), findsOneWidget);
    await _tap(tester, 'Best saved instance');
    await _tap(tester, 'Save');
    expect(
        InstanceActivityPreferences.preference(db, InstanceActivity.video)
            .backups,
        [InstanceActivityPreferences.bestSaved]);
    expect(
        InstanceActivityPreferences.preference(db, InstanceActivity.music)
            .backups,
        [PlaybackInstanceFallback.preference(db)]);
  });
}

Future<void> _open(WidgetTester tester,
    {bool television = false, InstanceActivity? activity}) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(builder: (context) {
      return Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) =>
                InstancesScreen(television: television, activity: activity),
          )),
          child: const Text('Open settings'),
        ),
      );
    }),
  ));
  await _tap(tester, 'Open settings');
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text).last;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var attempt = 0; attempt < 8; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}
