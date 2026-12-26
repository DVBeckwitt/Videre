import 'dart:async';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/settings/states/channel_notifications.dart';
import 'package:clipious/settings/views/components/channel_notifications.dart';
import 'package:clipious/settings/views/components/playlist_notifications.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documents;
  late Future<String> Function() path;
  final title = 'Long notification title ' * 30;
  final channel = ChannelNotification('channel', title, '', 0);
  final playlist = PlaylistNotification('playlist', 0, 0, title);

  Future<void> seed() async {
    await fileDb.upsertChannelNotification(channel);
    await fileDb.upsertPlaylistNotification(playlist);
  }

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('videre-settings-bells-');
    path = () async => documents.path;
    messenger.setMockMethodCallHandler(pathProvider, (_) => path());
    await seed();
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(pathProvider, null);
    await documents.delete(recursive: true);
  });

  test('older reads cannot restore deleted follows or emit after closing',
      () async {
    final stale = await Directory('${documents.path}/stale').create();
    path = () async => stale.path;
    await seed();
    path = () async => documents.path;

    Future<(bool, Object?)> check<T>(
        NotificationListCubit<T> cubit, T item) async {
      await cubit.stream.firstWhere((items) => items.isNotEmpty);
      final entered = Completer<void>();
      final release = Completer<String>();
      path = () {
        path = () async => documents.path;
        entered.complete();
        return release.future;
      };
      final older = cubit.getNotifications();
      await entered.future;
      final deleted = cubit.stream.firstWhere((items) => items.isEmpty);
      await cubit.deleteNotification(item);
      await deleted;
      release.complete(stale.path);
      await older;
      final keptDeletion = cubit.state.isEmpty;

      final pending = cubit.getNotifications();
      await cubit.close();
      try {
        await pending;
      } catch (error) {
        return (keptDeletion, error);
      }
      return (keptDeletion, null);
    }

    final channels = await check(ChannelNotificationListCubit([]), channel);
    final playlists = await check(PlaylistNotificationListCubit([]), playlist);
    expect([channels, playlists], [(true, null), (true, null)]);
  });

  testWidgets(
      'long channel and playlist names leave their remove buttons reachable',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
            body: SizedBox(
                width: 240,
                child: Column(children: [
                  Expanded(child: ChannelNotificationList()),
                  Expanded(child: PlaylistNotificationList())
                ])))));
    final lists = find.byType(ListView);
    final channels =
        tester.element(lists.first).read<ChannelNotificationListCubit>();
    final playlists =
        tester.element(lists.last).read<PlaylistNotificationListCubit>();
    await tester.runAsync(() async {
      await channels.getNotifications();
      await playlists.getNotifications();
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final id in ['channel', 'playlist']) {
      final row = find.byKey(ValueKey(id));
      final remove =
          find.descendant(of: row, matching: find.byIcon(Icons.clear));
      expect(remove.hitTestable(), findsOneWidget);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      final dialog = tester.element(find.byType(AlertDialog));
      final locals = AppLocalizations.of(dialog)!;
      expect(
          find.text(id == 'channel'
              ? locals.deleteChannelNotificationTitle
              : locals.deletePlaylistNotificationTitle),
          findsOneWidget);
      await tester.tap(find.text(locals.cancel));
      await tester.pumpAndSettle();
    }
  });
}
