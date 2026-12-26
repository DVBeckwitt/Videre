import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/views/components/music_artist_alias_dialog.dart';
import 'package:clipious/music/views/components/music_saved_song_title_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _App extends Cubit<AppState> implements AppCubit {
  _App() : super(AppState(0, null, HomeLayout()));

  void changeProfile() => emit(state.copyWith(profileId: 'other'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Library extends Fake implements MusicLibraryService {
  final writes = <String?>[];

  @override
  String? artistAlias(MusicArtistIdentity identity) => 'Alias';

  @override
  Future<bool> setArtistAlias(MusicArtistIdentity identity, String? alias,
      {required bool Function() isCurrent}) async {
    writes.add(alias);
    return true;
  }
}

void main() {
  const song = MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: 'test',
      title: 'Original',
      savedTitle: 'Edited');
  final field = find.byType(TextField);
  late _App app;
  late BuildContext page;

  Future<void> mount(WidgetTester tester) async {
    app = _App();
    addTearDown(app.close);
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (context) {
                    page = context;
                    return const Scaffold();
                  },
                )),
      ),
    ));
    await tester.pumpAndSettle();
  }

  bool current() => app.state.profileId == 'default';

  testWidgets('alias validation and TV Save restore the original name',
      (tester) async {
    await mount(tester);
    final library = _Library();
    final result = showMusicArtistAliasEditor(page,
        library: library,
        identity: const MusicArtistIdentity.device('artist'),
        originalName: 'Original',
        isCurrent: current);
    await tester.pumpAndSettle();
    expect(Navigator.of(page).canPop(), isTrue);
    expect(find.text('Alias'), findsOneWidget);
    await tester.enterText(field, '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text(AppLocalizations.of(page)!.musicArtistAliasInvalid),
        findsOneWidget);
    expect(library.writes, isEmpty);
    await tester.enterText(field, ' Original ');
    Focus.of(tester.element(find.text('Save'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(library.writes, [null]);
    await result;
  });

  testWidgets(
      'saved title keeps the draft on rejection and failed retry, then cancels',
      (tester) async {
    await mount(tester);
    final writes = <String?>[];
    final result = showSavedSongTitleEditor(page,
        entry: song, isCurrent: current, onSave: (value) async {
      writes.add(value);
      if (writes.length == 1) return false;
      throw StateError('failed write');
    });
    await tester.pumpAndSettle();
    expect(Navigator.of(page).canPop(), isFalse);
    expect(find.text('Edited'), findsOneWidget);
    await tester.enterText(field, '');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text(AppLocalizations.of(page)!.musicSavedSongTitleInvalid),
        findsOneWidget);
    await tester.enterText(field, ' New ');
    for (final label in ['Save', 'Use original title']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(find.text(AppLocalizations.of(page)!.musicLibraryActionError),
          findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, ' New ');
    }
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(writes, ['New', null]);
    await result;
  });

  for (final switchProfile in [false, true]) {
    final finish = switchProfile ? 'profile change' : 'successful save';
    testWidgets('$finish removes only the covered player editor',
        (tester) async {
      await mount(tester);
      final write = Completer<bool>();
      final result = showSavedSongTitleEditor(page,
          entry: song,
          inPlayer: true,
          isCurrent: current,
          onSave: (_) => write.future);
      await tester.pumpAndSettle();
      final navigator = Navigator.of(page);
      expect(navigator.canPop(), isTrue);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await navigator.maybePop();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).enabled, isFalse);
      unawaited(showDialog<void>(
          context: page,
          useRootNavigator: false,
          builder: (_) => const AlertDialog(title: Text('New dialog'))));
      await tester.pumpAndSettle();
      if (switchProfile) {
        app.changeProfile();
        await tester.pumpAndSettle();
        expect(find.byType(TextField, skipOffstage: false), findsNothing);
      }
      write.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('New dialog'), findsOneWidget);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(navigator.canPop(), isFalse);
      await result;
    });
  }
}
