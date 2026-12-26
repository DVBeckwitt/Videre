import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/states/video_filter.dart';
import 'package:clipious/settings/states/video_filter_edit.dart';
import 'package:clipious/settings/views/screens/video_filter.dart';
import 'package:clipious/settings/views/screens/video_filter_setup.dart';
import 'package:clipious/settings/views/tv/screens/filter_edit.dart';
import 'package:clipious/settings/views/tv/screens/filter_list.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/tv/components/tv_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _DelayedWrites extends Fake implements IDbClient {
  final writes = <Completer<void>>[];

  @override
  Future<void> upsertServer(Server server) => throw UnimplementedError();

  @override
  Future<void> saveFilter(VideoFilter filter) {
    final write = Completer<void>();
    writes.add(write);
    return write.future;
  }
}

class _ChannelLookup extends Service {
  late Completer<Channel> response = Completer<Channel>();
  bool? markSeen;
  int requests = 0;
  @override
  int sessionRevision = 0;

  @override
  Future<Channel> getChannel(String channelId,
      {bool saveLastSeen = true, Server? serverOverride}) {
    requests++;
    markSeen = saveLastSeen;
    return response.future;
  }
}

Channel _channel(String id) => Channel('Creator $id', id, '', null, [], 0, null,
    null, false, null, '', null, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => db = await SembastSqfDb.createInMemory());
  tearDown(() => db.close());

  group('channel filter', () {
    const originalId = 'UCabcdefghijklmnopqrstuv';
    late _ChannelLookup lookup;
    late VideoFilter filter;

    setUp(() async {
      final originalService = service;
      addTearDown(() => service = originalService);
      service = lookup = _ChannelLookup();
      filter = VideoFilter(value: 'title', channelId: originalId);
      await db.saveFilter(filter);
    });

    VideoFilterEditCubit edit() {
      final cubit = VideoFilterEditCubit(VideoFilterEditState(filter: filter));
      addTearDown(cubit.close);
      return cubit;
    }

    test('filter drafts reject invalid input and reset the old type', () async {
      final cubit = edit();
      cubit.valueController.text = '[';
      expect(cubit.isFilterValid(), isFalse);
      expect(await cubit.onSave(), isFalse);
      expect(db.getAllFilters().single.value, 'title');
      cubit.valueController.text = '^title';
      expect(cubit.isFilterValid(), isTrue);
      cubit.setType(FilterType.length);
      expect(cubit.valueController.text, isEmpty);
      cubit.setOperation(FilterOperation.lowerThan);
      cubit.valueController.text = '3m';
      expect(cubit.isFilterValid(), isFalse);
      expect(await cubit.onSave(), isFalse);
      cubit.valueController.text = '180';
      expect(await cubit.onSave(), isTrue);
      expect(db.getAllFilters().single.value, '180');
    });

    test('old broken clock values open as editable defaults', () {
      filter.startTime = 'no time';
      filter.endTime = '25:00:00';
      final draft = edit().state.filter!;
      expect(draft.startTime, defaultStartTime);
      expect(draft.endTime, defaultEndTime);
      expect(filter.startTime, 'no time');
    });

    testWidgets('TV filter keyboard Back keeps the visible draft in sync',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: TvFilterEditSettingsScreen(),
      ));
      await tester.pumpAndSettle();
      final field = find.byType(TvTextField);
      final context = tester.element(field);
      final cubit = context.read<VideoFilterEditCubit>();
      final input = tester.widget<TvTextField>(field);
      unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => TvTextFieldScreen(
              controller: input.controller, onSubmitted: input.onSubmitted))));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'new draft');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(input.controller.text, 'new draft');
      expect(cubit.state.filter?.value, 'new draft');
      expect(db.getAllFilters(), hasLength(1));
    });

    test('saving before channel lookup keeps the existing scope', () async {
      final cubit = edit();
      cubit.valueController.text = 'updated';
      await cubit.onSave();
      final saved = db.getAllFilters().single;
      expect(saved.uuid, filter.uuid);
      expect(saved.value, 'updated');
      expect(saved.channelId, originalId);
      lookup.response.complete(_channel(originalId));
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.channel?.authorId, originalId);
    });

    test('a late lookup cannot replace a new channel selection', () async {
      final cubit = edit();
      final replacement = _channel('replacement');
      cubit.selectChannel(replacement);
      lookup.response.complete(_channel(originalId));
      await Future<void>.delayed(Duration.zero);
      await cubit.onSave();
      expect(db.getAllFilters().single.channelId, replacement.authorId);
      expect(cubit.state.channel, same(replacement));
      expect(filter.channelId, originalId);
    });

    test('clearing the channel retires its pending name and hide-all flag',
        () async {
      filter.filterAll = true;
      final cubit = edit();
      cubit.channelClear();
      lookup.response.complete(_channel(originalId));
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.channel, isNull);
      expect(cubit.state.filter?.filterAll, isFalse);
      expect(cubit.state.filter?.channelId, isNull);
      expect(filter.filterAll, isTrue);
    });

    test('a mismatched lookup cannot label or retarget a filter', () async {
      final cubit = edit();
      lookup.response.complete(_channel('wrong'));
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.channel, isNull);
      await cubit.onSave();
      expect(db.getAllFilters().single.channelId, originalId);
    });

    test('an unavailable channel still permits a scoped edit', () async {
      final cubit = edit();
      lookup.response.completeError(StateError('offline'));
      await Future<void>.delayed(Duration.zero);
      await cubit.onSave();
      expect(db.getAllFilters().single.channelId, originalId);
    });

    test('leaving the editor retires the pending lookup', () async {
      final cubit = VideoFilterEditCubit(VideoFilterEditState(filter: filter));
      await cubit.close();
      lookup.response.complete(_channel(originalId));
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.channel, isNull);
    });

    for (final tv in [true, false]) {
      final platform = tv ? 'TV' : 'phone';
      testWidgets('$platform filter explains invalid patterns and durations',
          (tester) async {
        tester.view.physicalSize = const Size(1024, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final draft = VideoFilter(value: '[');
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: tv
              ? TvFilterEditSettingsScreen(filter: draft)
              : VideoFilterSetupScreen(filter: draft),
        ));
        await tester.pumpAndSettle();
        final invalid = find.text('Enter a valid regular expression.');
        expect(invalid, findsOneWidget);
        final cubit = tester.element(invalid).read<VideoFilterEditCubit>();
        cubit.setType(FilterType.length);
        cubit.setOperation(FilterOperation.higherThan);
        cubit.valueController.text = '12s';
        await tester.pumpAndSettle();
        const message = 'Enter a whole number of seconds.';
        expect(find.text(message), findsOneWidget);
        cubit.valueController.text = '12';
        await tester.pumpAndSettle();
        expect(find.text(message), findsNothing);
        expect(cubit.isFilterValid(), isTrue);
      });

      Future<void> showGroups(WidgetTester tester) async {
        await tester.pumpWidget(MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: tv
                ? const TvFilterListSettingsScreen()
                : const VideoFilterSettingsScreen()));
        await tester.pump();
        expect(lookup.requests, 1);
      }

      testWidgets('$platform filter groups keep scoped labels offline',
          (tester) async {
        await showGroups(tester);
        lookup.response.completeError(StateError('offline'));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text(originalId), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(lookup.markSeen, isFalse);

        lookup.response = Completer<Channel>();
        tester
            .element(find.text(originalId))
            .read<VideoFilterCubit>()
            .refreshFilters();
        // Deliver the Cubit update, then rebuild the list before replying.
        await tester.pump();
        await tester.pump();
        expect(lookup.requests, 2);
        lookup.response.complete(_channel(originalId));
        await tester.pumpAndSettle();
        expect(find.text('Creator $originalId'), findsOneWidget);
      });

      testWidgets('$platform filter groups retire lookups after closing',
          (tester) async {
        await showGroups(tester);
        await tester.pumpWidget(const SizedBox.shrink());
        lookup.response.complete(_channel(originalId));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      testWidgets('$platform filter groups reuse metadata across edits',
          (tester) async {
        await showGroups(tester);
        Finder row(VideoFilter item) =>
            find.byKey(ValueKey(tv ? item.uuid : 'filter-${item.uuid}'));
        final original = row(filter);
        final cubit = tester.element(original).read<VideoFilterCubit>();
        FocusNode? focus;
        if (tv) {
          final tile =
              find.descendant(of: original, matching: find.byType(ListTile));
          focus = Focus.of(tester.element(tile));
          focus.requestFocus();
          await tester.pump();
          expect(focus.hasPrimaryFocus, isTrue);
        }
        final other = VideoFilter(value: 'second', channelId: originalId);
        await tester.runAsync(() => db.saveFilter(other));
        cubit.refreshFilters();
        await tester.pump();
        expect(lookup.requests, 1);
        expect(row(other), findsOneWidget);
        lookup.response.complete(_channel(originalId));
        await tester.pumpAndSettle();
        expect(find.text('Creator $originalId'), findsOneWidget);
        if (tv) expect(focus!.hasPrimaryFocus, isTrue);
        final global = VideoFilter(value: 'unscoped');
        await tester.runAsync(() async {
          await db.deleteFilter(other);
          await db.saveFilter(global);
        });
        cubit.refreshFilters();
        await tester.pumpAndSettle();
        expect(row(other), findsNothing);
        expect(original, findsOneWidget);
        expect(tester.getTopLeft(row(global)).dy,
            lessThan(tester.getTopLeft(original).dy));
        expect(lookup.requests, 1);
        if (tv) expect(focus!.hasPrimaryFocus, isTrue);

        lookup.sessionRevision++;
        lookup.response = Completer<Channel>()..complete(_channel('wrong'));
        cubit.refreshFilters();
        await tester.pumpAndSettle();
        expect(lookup.requests, 2);
        expect(find.text(originalId), findsOneWidget);
        expect(find.text('Creator $originalId'), findsNothing);
      });

      testWidgets(
          '${tv ? 'TV' : 'phone'} waits for save, permits retry and leaves a covering dialog open',
          (tester) async {
        final router = RootStackRouter.build(routes: [
          AutoRoute(
              path: '/',
              page: PageInfo('List', builder: (_) => const SizedBox())),
          AutoRoute(
              path: '/edit',
              page: PageInfo('Editor',
                  builder: (_) => tv
                      ? TvFilterEditSettingsScreen(filter: filter)
                      : VideoFilterSetupScreen(filter: filter))),
        ]);
        addTearDown(router.dispose);
        await tester.pumpWidget(MaterialApp.router(
          routerConfig: router.config(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ));
        await tester.pumpAndSettle();
        unawaited(router.pushPath('/edit'));
        await tester.pumpAndSettle();
        final save = find.text('Save');
        await tester.scrollUntilVisible(save, 200,
            scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        final originalDb = db;
        final delayed = _DelayedWrites();
        db = delayed;
        addTearDown(() => db = originalDb);
        Future<void> submit() async {
          if (tv) {
            Focus.of(tester.element(save)).requestFocus();
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.select);
          } else {
            await tester.tap(save);
          }
          await tester.pumpAndSettle();
        }

        await submit();
        expect(delayed.writes, hasLength(1));
        expect(save, findsOneWidget);
        await submit();
        expect(delayed.writes, hasLength(1));
        delayed.writes.single.completeError(StateError('write failed'));
        await tester.pumpAndSettle();
        expect(find.text('Error'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await submit();
        expect(delayed.writes, hasLength(2));
        unawaited(showDialog<void>(
            context: tester.element(save),
            builder: (_) => const AlertDialog(title: Text('New dialog'))));
        await tester.pumpAndSettle();
        delayed.writes.last.complete();
        await tester.pumpAndSettle();
        expect(find.text('New dialog'), findsOneWidget);
        expect(router.current.name, 'Editor');
        Navigator.of(tester.element(find.text('New dialog'))).pop();
        await tester.pumpAndSettle();
        await submit();
        expect(delayed.writes, hasLength(3));
        delayed.writes.last.complete();
        await tester.pumpAndSettle();
        expect(router.current.name, 'List');
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets(
          '${tv ? 'TV' : 'phone'} shows the saved channel until its name loads',
          (tester) async {
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: tv
              ? TvFilterEditSettingsScreen(filter: filter)
              : VideoFilterSetupScreen(filter: filter),
        ));
        await tester.pump();
        final pending = find.textContaining(originalId, findRichText: true);
        expect(pending, findsOneWidget);
        expect(lookup.markSeen, isFalse);
        final tile =
            find.ancestor(of: pending, matching: find.byType(ListTile));
        if (tv) {
          Focus.of(tester.element(tile)).requestFocus();
          await tester.pump();
          expect(Focus.of(tester.element(tile)).hasPrimaryFocus, isTrue);
        }
        lookup.response.complete(_channel(originalId));
        await tester.pumpAndSettle();
        final label =
            find.textContaining('Creator $originalId', findRichText: true);
        expect(label, findsOneWidget);
        if (tv) expect(Focus.of(tester.element(tile)).hasPrimaryFocus, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  });

  testWidgets('filter removal requires a hold and explicit confirmation',
      (tester) async {
    final filter = VideoFilter(value: 'keep me');
    await tester.runAsync(() => db.saveFilter(filter));
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: VideoFilterSettingsScreen(),
    ));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('filter-${filter.uuid}'));
    await tester.drag(row, const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.drag(row, const Offset(600, 0));
    await tester.pumpAndSettle();
    expect(db.getAllFilters().map((item) => item.uuid), [filter.uuid]);
    expect(row, findsOneWidget);

    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(db.getAllFilters(), hasLength(1));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(db.getAllFilters(), hasLength(1));

    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(db.getAllFilters(), isEmpty);
    expect(row, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
