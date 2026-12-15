import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/motion.dart';
import '../../services/watch_cast_sender.dart';
import '../../services/watch_cast_session.dart';
import '../../services/watch_cast_source.dart';
import '../../states/player.dart';

Future<void> showWatchOutputPicker(
  BuildContext context,
  PlayerCubit player, {
  required Future<void> Function() openVidereTv,
  required Future<void> Function() disconnectVidereTv,
  required bool videreConnected,
}) async {
  final useVidere = await showDialog<bool>(
    context: context,
    animationStyle: AppMotion.dialogStyle(context),
    builder: (_) => _WatchOutputPicker(
      player: player,
      videreConnected: videreConnected,
      disconnectVidereTv: disconnectVidereTv,
    ),
  );
  if (useVidere == true && context.mounted) await openVidereTv();
}

class _WatchOutputPicker extends StatefulWidget {
  final PlayerCubit player;
  final bool videreConnected;
  final Future<void> Function() disconnectVidereTv;

  const _WatchOutputPicker({
    required this.player,
    required this.videreConnected,
    required this.disconnectVidereTv,
  });

  @override
  State<_WatchOutputPicker> createState() => _WatchOutputPickerState();
}

class _WatchOutputPickerState extends State<_WatchOutputPicker> {
  final _address = TextEditingController();
  final _receivers =
      <(WatchCastKind, String, String?, int?), WatchCastReceiver>{};
  Set<(WatchCastKind, String, String?, int?)> _availableReceivers = const {};

  bool get _discoverSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  Timer? _refresh;
  bool _loading = false;
  bool _showAddress = false;
  bool _discoveryFailed = false;
  bool _invalidAddress = false;
  bool _transitioning = false;
  bool _videreConnected = false;
  double? _dragPosition;

  @override
  void initState() {
    super.initState();
    _videreConnected = widget.videreConnected;
    if (_discoverSupported) unawaited(_discover());
  }

  Future<void> _discover() async {
    try {
      await startWatchCastDiscovery();
      if (!mounted) {
        await stopWatchCastDiscovery();
        return;
      }
      _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
        unawaited(_readReceivers());
      });
      await _readReceivers();
    } catch (_) {
      if (mounted) setState(() => _discoveryFailed = true);
    }
  }

  Future<void> _readReceivers() async {
    if (_loading) return;
    _loading = true;
    try {
      final next = await discoverWatchCastReceivers();
      if (mounted) {
        setState(() {
          _availableReceivers = {
            for (final receiver in next)
              (receiver.kind, receiver.id, receiver.address, receiver.port),
          };
          for (final receiver in next) {
            _receivers[(
              receiver.kind,
              receiver.id,
              receiver.address,
              receiver.port
            )] = receiver;
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _discoveryFailed = true);
    } finally {
      _loading = false;
    }
  }

  Future<void> _choose(WatchCastReceiver receiver) => _transition(() async {
        await widget.disconnectVidereTv();
        if (mounted) setState(() => _videreConnected = false);
        await watchCastSession.start(widget.player, receiver);
      });

  Future<void> _transition(Future<void> Function() action) async {
    if (_transitioning) return;
    setState(() {
      _transitioning = true;
      _dragPosition = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _discoveryFailed = true);
    } finally {
      if (mounted) setState(() => _transitioning = false);
    }
  }

  void _connectAddress() {
    final address = InternetAddress.tryParse(_address.text.trim());
    if (address == null || !isWatchCastLanAddress(address)) {
      setState(() => _invalidAddress = true);
      return;
    }
    setState(() => _invalidAddress = false);
    unawaited(_choose(WatchCastReceiver(
      WatchCastKind.fcast,
      address.address,
      address.address,
      address: address.address,
      port: 46899,
    )));
  }

  @override
  void dispose() {
    _refresh?.cancel();
    if (_discoverSupported) {
      unawaited(stopWatchCastDiscovery().catchError((_) {}));
    }
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: watchCastSession,
      builder: (context, _) {
        final session = watchCastSession;
        final receiver = session.receiver;
        final available = !_transitioning && !session.busy;
        final length = widget.player.duration.inMilliseconds.toDouble();
        final time = session.position.inMilliseconds.toDouble();
        final message = switch (session.failure) {
          WatchCastFailure.unsupportedVideo => locals.watchCastUnsupportedVideo,
          WatchCastFailure.unsupportedRoute => locals.watchCastUnsupportedRoute,
          WatchCastFailure.unsupportedReceiver =>
            locals.watchCastUnsupportedReceiver,
          WatchCastFailure.noProgress => locals.watchCastNoProgress,
          WatchCastFailure.connectionLost => locals.watchCastConnectionLost,
          WatchCastFailure.unavailable => locals.remoteConnectionFailed,
          null => null,
        };
        return AlertDialog(
          title: Text(locals.watchOutputPicker),
          content: SizedBox(
            width: 420,
            height: (MediaQuery.sizeOf(context).height * .56).clamp(0, 490),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    autofocus: true,
                    leading: const Icon(Icons.smartphone),
                    title: Text(locals.watchOutputThisDevice),
                    selected: receiver == null && !_videreConnected,
                    onTap: available
                        ? () => _transition(() async {
                              await watchCastSession.stop();
                              await widget.disconnectVidereTv();
                              if (mounted) {
                                setState(() => _videreConnected = false);
                              }
                            })
                        : null,
                  ),
                  ListTile(
                    leading: const Icon(Icons.tv),
                    title: const Text('Videre TV'),
                    selected: _videreConnected,
                    onTap: available
                        ? () => _transition(() async {
                              await watchCastSession.stop();
                              if (context.mounted) {
                                Navigator.of(context).pop(true);
                              }
                            })
                        : null,
                  ),
                  if (receiver != null)
                    ListTile(
                      leading: const Icon(Icons.cast_connected),
                      title: Text(receiver.name),
                      subtitle: Text(receiver.kind == WatchCastKind.fcast
                          ? 'FCast'
                          : 'Chromecast'),
                      selected: true,
                      trailing: session.active
                          ? IconButton(
                              tooltip: session.isPlaying
                                  ? locals.remotePause
                                  : locals.remotePlay,
                              icon: Icon(session.isPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow),
                              onPressed: session.isPlaying
                                  ? session.pause
                                  : session.play,
                            )
                          : const SizedBox.square(
                              dimension: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                    ),
                  if (session.active && length > 0)
                    Slider(
                      max: length,
                      value: (_dragPosition ?? time).clamp(0, length),
                      label: Duration(
                              milliseconds: (_dragPosition ?? time).round())
                          .toString()
                          .split('.')
                          .first,
                      onChanged: (value) =>
                          setState(() => _dragPosition = value),
                      onChangeEnd: (value) {
                        session.seek(Duration(milliseconds: value.round()));
                        setState(() => _dragPosition = null);
                      },
                    ),
                  if (_discoverSupported && receiver == null) ...[
                    const Divider(),
                    if (_showAddress)
                      TextField(
                        controller: _address,
                        decoration: InputDecoration(
                          labelText: locals.watchCastFcastAddress,
                          hintText: '192.168.1.10',
                          errorText: _invalidAddress
                              ? locals.remoteInvalidAddress
                              : null,
                        ),
                        onSubmitted:
                            available ? (_) => _connectAddress() : null,
                      ),
                    for (final entry in _receivers.entries)
                      ListTile(
                        key: ValueKey(entry.key),
                        leading: const Icon(Icons.cast),
                        title: Text(entry.value.name),
                        subtitle: Text(entry.value.kind == WatchCastKind.fcast
                            ? 'FCast'
                            : 'Chromecast'),
                        onTap:
                            available && _availableReceivers.contains(entry.key)
                                ? () => _choose(entry.value)
                                : null,
                      ),
                    if (_availableReceivers.isEmpty && !_discoveryFailed)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(locals.watchCastLooking),
                      ),
                    if (_discoveryFailed)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(locals.watchCastDiscoveryUnavailable),
                      ),
                  ],
                  if (message != null)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Semantics(liveRegion: true, child: Text(message)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            if (_discoverSupported && receiver == null)
              TextButton(
                key: const ValueKey('watch-fcast-manual'),
                onPressed: available
                    ? _showAddress
                        ? _connectAddress
                        : () => setState(() => _showAddress = true)
                    : null,
                child: Text(_showAddress
                    ? locals.remoteConnect
                    : locals.watchCastFcastAddress),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(locals.remoteClose),
            ),
          ],
        );
      },
    );
  }
}
