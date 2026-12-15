import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show db, service;
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/activity_instance_route.dart';
import '../../../network/network_proxy.dart';
import '../../../player/models/music_startup_budget.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../videos/models/video.dart';
import '../../models/music_catalog_search.dart';
import '../../models/music_track.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_recommendation_playability.dart';
import '../../services/music_video_match.dart';
import '../../services/shared_music_queue.dart';
import '../../services/shared_music_queue_catalog.dart';

final _hosts = Expando<_QueueHost>();
typedef _HostQueue = SharedMusicQueue<MusicTrack, Video>;

bool canShareMusicQueue(PlayerCubit player) =>
    !player.isClosed &&
    !player.state.isClosing &&
    !player.state.isHidden &&
    player.state.currentQueueId != null &&
    player.isMusicAudio;

Future<void> showSharedMusicQueue(
        BuildContext context, PlayerCubit player, AppCubit app) =>
    showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (_) => PlayerModalBackHandler(
        priority: 5,
        child: _SharedMusicQueueDialog(
          host: _hosts[player] ??= _QueueHost(player, app),
        ),
      ),
    );

class _QueueHost {
  final PlayerCubit player;
  final AppCubit app;
  _HostQueue? queue;
  bool _starting = false;

  _QueueHost(this.player, this.app);

  Future<_HostQueue?> start(InternetAddress address) async {
    if (_starting || queue != null) return null;
    final database = db;
    final profileId = app.state.profileId;
    final account = app.state.server;
    final catalog = musicCatalogService;
    final api = service;
    final apiRevision = api.sessionRevision;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    final routeChanges = InstanceActivityPreferences.revision;
    final routeRevision = routeChanges.value;
    final primary = ActivityInstanceRoute.primaryFor(
        database, InstanceActivity.music, account);
    if (primary == null) return null;
    bool current() =>
        canShareMusicQueue(player) &&
        !app.isClosed &&
        identical(db, database) &&
        app.state.profileId == profileId &&
        database.profileId == profileId &&
        app.state.server == account &&
        identical(catalog, musicCatalogService) &&
        identical(api, service) &&
        api.sessionRevision == apiRevision &&
        !proxy.isChanging &&
        proxy.revision == proxyRevision &&
        routeChanges.value == routeRevision &&
        ActivityInstanceRoute.primaryFor(
                database, InstanceActivity.music, account) ==
            primary;
    if (!current()) return null;
    final playability =
        MusicRecommendationPlayability.forProfile(database, profileId);
    _starting = true;
    try {
      final session = await SharedMusicQueue.start<MusicTrack, Video>(
        address: address,
        isCurrent: current,
        search: (query, current) async {
          final page = await MusicStartupBudget.speculate(() =>
              catalog.searchPage(query, MusicCatalogSearchType.songs, 1,
                  isCurrent: current));
          if (!current()) return const [];
          final songs = <SharedQueueSong<MusicTrack>>[];
          for (final hit in page.hits.whereType<MusicCatalogSongHit>()) {
            final video = hit.track.toVideo();
            if (video.canRoutePublicly &&
                automaticMusicCandidate(video) &&
                musicVideoAllowed(video)) {
              songs.add((
                id: video.videoId,
                title: hit.track.title,
                artist: hit.track.artists.join(', '),
                item: hit.track,
              ));
            }
          }
          return songs;
        },
        resolve: (track, current) => resolveSharedMusicQueueCandidate(
            track.toVideo(),
            playability: playability,
            isCurrent: current),
        append: (video) {
          if (!current() || !musicVideoAllowed(video)) {
            return Future.value(false);
          }
          return player.enqueueMusicSongs([video], next: false);
        },
      );
      if (!current()) {
        await session.end();
        return null;
      }
      queue = session;
      late final StreamSubscription<PlayerState> playerChanges;
      late final StreamSubscription<AppState> profileChanges;
      late final StreamSubscription<void> sessionChanges;
      void check() {
        if (session.active) return;
        if (identical(queue, session)) queue = null;
        player.removeBeforeProfileSwitch(session.end);
        proxy.changes.removeListener(check);
        routeChanges.removeListener(check);
        unawaited(sessionChanges.cancel());
        unawaited(playerChanges.cancel());
        unawaited(profileChanges.cancel());
        unawaited(session.end());
      }

      playerChanges = player.stream.listen((_) => check(), onDone: check);
      profileChanges = app.stream.listen((_) => check(), onDone: check);
      sessionChanges = session.changes.listen((_) => check());
      player.addBeforeProfileSwitch(session.end);
      proxy.changes.addListener(check);
      routeChanges.addListener(check);
      return session;
    } finally {
      _starting = false;
    }
  }
}

class _SharedMusicQueueDialog extends StatefulWidget {
  final _QueueHost host;

  const _SharedMusicQueueDialog({required this.host});

  @override
  State<_SharedMusicQueueDialog> createState() =>
      _SharedMusicQueueDialogState();
}

class _SharedMusicQueueDialogState extends State<_SharedMusicQueueDialog> {
  late final Future<List<InternetAddress>> _addresses;
  _HostQueue? _session;
  StreamSubscription<void>? _sessionChanges;
  InternetAddress? _address;
  bool _starting = false;
  bool _startFailed = false;

  @override
  void initState() {
    super.initState();
    _session = widget.host.queue;
    _addresses = sharedMusicQueueAddresses();
    _sessionChanges = _session?.changes.listen((_) => _changed());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    unawaited(_sessionChanges?.cancel());
    super.dispose();
  }

  Future<void> _start(InternetAddress address) async {
    setState(() {
      _starting = true;
      _startFailed = false;
    });
    _HostQueue? session;
    try {
      session = await widget.host.start(address);
    } on SocketException {
      // The selected interface may have changed after the list was loaded.
    }
    if (!mounted) return;
    setState(() {
      unawaited(_sessionChanges?.cancel());
      _session = session;
      _sessionChanges = session?.changes.listen((_) => _changed());
      _starting = false;
      _startFailed = session == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final active = session?.active == true;
    final labels = MaterialLocalizations.of(context);
    final strings = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(strings.musicQueueShare),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: active ? _sharing(session!, strings) : _setup(strings),
        ),
      ),
      actions: [
        if (active)
          TextButton(
            onPressed: session!.end,
            child: Text(strings.musicQueueShareEnd),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(labels.closeButtonLabel),
        ),
      ],
    );
  }

  Widget _setup(AppLocalizations strings) =>
      FutureBuilder<List<InternetAddress>>(
        future: _addresses,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final addresses = snapshot.data ?? const [];
          if (addresses.isEmpty) {
            return Text(strings.musicQueueShareNoNetwork);
          }
          final address =
              _address ?? (addresses.length == 1 ? addresses.single : null);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(strings.musicQueueShareNetworkHint),
              const SizedBox(height: 12),
              DropdownButton<InternetAddress>(
                value: address,
                isExpanded: true,
                hint: Text(strings.musicQueueSharePickNetwork),
                items: [
                  for (final candidate in addresses)
                    DropdownMenuItem(
                      value: candidate,
                      child: Text(candidate.address),
                    ),
                ],
                onChanged: _starting
                    ? null
                    : (value) => setState(() => _address = value),
              ),
              if (_startFailed) Text(strings.musicQueueShareStartFailed),
              FilledButton(
                onPressed:
                    _starting || address == null ? null : () => _start(address),
                child: Text(strings.musicQueueShareStart),
              ),
            ],
          );
        },
      );

  Widget _sharing(_HostQueue session, AppLocalizations strings) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (session.invitationExpired)
            Text(strings.musicQueueShareExpired)
          else ...[
            Text(strings.musicQueueShareJoinHint),
            const SizedBox(height: 8),
            Center(
              child: Semantics(
                image: true,
                label: strings.musicQueueShareQr,
                child: CustomPaint(
                  size: const Size.square(180),
                  painter: _QueueQrPainter(session.invitation),
                ),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: SelectableText(session.address),
              subtitle: SelectableText(session.code),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                tooltip: strings.musicQueueShareCopy,
                onPressed: () => Clipboard.setData(
                    ClipboardData(text: '${session.address}\n${session.code}')),
              ),
            ),
          ],
          if (session.guests.isEmpty)
            Text(strings.musicQueueShareNoGuests)
          else
            for (final guest in session.guests)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(strings.musicQueueShareGuest(guest.number)),
                trailing: TextButton(
                  onPressed: () => session.revoke(guest),
                  child: Text(strings.musicQueueShareRevoke),
                ),
              ),
        ],
      );
}

class _QueueQrPainter extends CustomPainter {
  final String value;
  late final QrImage _image = QrImage(QrCode.fromData(
    data: value,
    errorCorrectLevel: QrErrorCorrectLevel.M,
  ));

  _QueueQrPainter(this.value);

  @override
  void paint(Canvas canvas, Size size) {
    final count = _image.moduleCount;
    final cell = (size.shortestSide / (count + 8)).floorToDouble();
    final origin = (size.shortestSide - cell * count) / 2;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final dark = Paint()..color = Colors.black;
    for (var row = 0; row < count; row++) {
      for (var column = 0; column < count; column++) {
        if (_image.isDark(row, column)) {
          canvas.drawRect(
            Rect.fromLTWH(
                origin + column * cell, origin + row * cell, cell, cell),
            dark,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QueueQrPainter oldDelegate) => value != oldDelegate.value;
}
