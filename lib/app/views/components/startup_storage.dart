import 'dart:async';

import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/no_server_selected.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

final _log = Logger('Startup');
const _televisionProbeLimit = Duration(seconds: 3);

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
    var stage = 'local storage';
    try {
      if (!storageReady) {
        await prepareStorage();
        storageReady = true;
      }
      stage = 'account lookup';
      Server? server;
      try {
        server = await selectServer();
      } on NoServerSelected {
        // Only a profile with no saved server follows the welcome flow.
      }
      stage = 'device mode';
      // The optional capability query must not hold the app or its headless
      // audio engine. A late result cannot replace the route chosen here.
      final television = await detectTelevision().timeout(
        _televisionProbeLimit,
        onTimeout: () {
          _log.info('Device mode check timed out. Opening the mobile layout.');
          return false;
        },
      );
      return (server: server, television: television);
    } catch (error) {
      // The exported log can include this failure once storage is available.
      // Keep only a fixed stage name and the exception class.
      _log.info('Startup failed during $stage (${error.runtimeType})');
    } finally {
      loading.cancel();
    }
    // Wait for the failed attempt to finish before offering another one.
    final retry = Completer<void>();
    show(_StartupStorageView(
      libraryRecovery: !storageReady,
      onRetry: () {
        if (!retry.isCompleted) retry.complete();
      },
    ));
    await retry.future;
    show(const _StartupStorageView());
  }
}

class _StartupStorageView extends StatelessWidget {
  const _StartupStorageView({this.onRetry, this.libraryRecovery = false});
  final VoidCallback? onRetry;
  final bool libraryRecovery;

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
                          Text(
                              libraryRecovery
                                  ? strings.profileRecoveryRequired
                                  : strings.startupRecoveryRequired,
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
