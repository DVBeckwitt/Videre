import 'dart:async';

import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

/// The engine can start for audio without a window. Start work immediately,
/// without waiting for a widget to mount or a frame to be drawn.
Future<void> openStartupStorage(Future<void> Function() open,
    {void Function(Widget) show = runApp}) async {
  // Keep the native splash for quick opens. Only the real app can read
  // accounts, dispatch intents or start requests with the saved proxy.
  final loading = Timer(const Duration(milliseconds: 300),
      () => show(const _StartupStorageView()));
  while (true) {
    try {
      await open();
      return;
    } catch (error, stack) {
      Logger('Startup').warning(
          'Unable to open the library (${error.runtimeType})', null, stack);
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
