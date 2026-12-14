import 'dart:async';

import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/no_server_selected.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

/// Keep the first-frame fallback active until the initial route is known.
/// The audio engine can start without an Activity, so use no frame barrier.
Future<({Server? server, bool television})> prepareStartupSession({
  required Future<void> Function() prepareStorage,
  required Future<Server> Function() selectServer,
  required Future<bool> Function() detectTelevision,
  void Function(Widget) show = runApp,
}) async {
  final loading = Timer(const Duration(milliseconds: 300),
      () => show(const _StartupStorageView()));
  var storageReady = false;
  while (true) {
    try {
      if (!storageReady) {
        await prepareStorage();
        storageReady = true;
      }
      Server? server;
      try {
        server = await selectServer();
      } on NoServerSelected {
        // Only a profile with no saved server follows the welcome flow.
      }
      return (server: server, television: await detectTelevision());
    } catch (error, stack) {
      Logger('Startup').warning(
          'Unable to prepare the app (${error.runtimeType})', null, stack);
    } finally {
      loading.cancel();
    }
    // Wait for the failed attempt to finish before offering another one.
    final retry = Completer<void>();
    show(_StartupStorageView(onRetry: () {
      if (!retry.isCompleted) retry.complete();
    }));
    await retry.future;
    show(const _StartupStorageView());
  }
}

class _StartupStorageView extends StatelessWidget {
  const _StartupStorageView({this.onRetry});
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        darkTheme: ThemeData.dark(),
        builder: (context, _) {
          final strings = AppLocalizations.of(context)!;
          return Scaffold(
            body: SafeArea(
              child: Center(
                child: onRetry == null
                    ? const CircularProgressIndicator()
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(strings.profileRecoveryRequired,
                              textAlign: TextAlign.center),
                          const SizedBox(height: 16),
                          FilledButton(
                              autofocus: true,
                              onPressed: onRetry,
                              child: Text(strings.retry)),
                        ]),
                      ),
              ),
            ),
          );
        },
      );
}
