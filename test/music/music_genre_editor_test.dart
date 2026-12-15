import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_genre_preferences.dart';
import 'package:clipious/music/views/screens/music_genre_editor.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const catalog = ['pop', 'jazz', 'rock'];
  late SembastSqfDb db;
  setUp(() async => db = await SembastSqfDb.createInMemory());
  tearDown(() async => db.close());

  test('all hidden persists per profile while new genres appear by default',
      () async {
    final owner = db.forProfile(db.profileId);
    var prefs = MusicGenrePreferences.read(owner, catalog);
    expect(prefs.visible, catalog);
    for (final id in catalog) {
      prefs = prefs.withVisibility(id, false);
    }
    await prefs.save(owner);
    expect(MusicGenrePreferences.read(owner, catalog).visible, isEmpty);
    expect(MusicGenrePreferences.read(owner, catalog).hasCustomOrder, isFalse);
    final next = await db.createProfile('Another listener');
    expect(MusicGenrePreferences.read(db.forProfile(next.id), catalog).visible,
        catalog);
    expect(MusicGenrePreferences.read(owner, [...catalog, 'soul']).visible,
        ['soul']);
  });

  test('reads known IDs in saved order and handles a damaged setting',
      () async {
    await db.saveSetting(SettingsValue(MusicGenrePreferences.settingName,
        '{"order":["rock",4,"rock","removed","pop"],"hidden":["rock",null,"removed"]}'));
    final prefs = MusicGenrePreferences.read(db, catalog);
    expect(prefs.order, ['rock', 'pop', 'jazz']);
    expect(prefs.hidden, {'rock'});
    expect(prefs.hasCustomOrder, isTrue);
    expect(prefs.withVisibility('rock', true).visible, prefs.order);
    await db.saveSetting(SettingsValue(MusicGenrePreferences.settingName, '{'));
    expect(MusicGenrePreferences.read(db, catalog).visible, catalog);
  });

  testWidgets(
      'cancel discards edits and a failed save keeps the reordered draft',
      (tester) async {
    final initial = MusicGenrePreferences.read(db, catalog);
    MusicGenrePreferences? saved;
    var attempts = 0;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: Builder(
              builder: (context) => TextButton(
                    child: const Text('Edit'),
                    onPressed: () => MusicGenreEditor.open(context,
                        preferences: initial,
                        label: (id) => id,
                        onSave: (draft) async {
                          if (++attempts == 1) throw StateError('failed write');
                          saved = draft;
                        }),
                  ))),
    ));

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-genre-jazz-toggle')));
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(attempts, 0);

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<SwitchListTile>(
                find.byKey(const ValueKey('music-genre-jazz-toggle')))
            .value,
        isTrue);
    final drag = find.descendant(
      of: find.byKey(const ValueKey('music-genre-rock')),
      matching: find.byType(ReorderableDragStartListener),
    );
    await tester.drag(drag, const Offset(0, -110));
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('music-genres-save'));
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Could not save the change. Try again.'), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved?.order.first, 'rock');
    expect(find.byType(MusicGenreEditor), findsNothing);
  });
}
