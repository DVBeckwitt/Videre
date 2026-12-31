import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/content_filter/community_filter_widgets.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_collection_order.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_search_text.dart';
import 'package:clipious/music/models/music_song_selection.dart';
import 'package:clipious/music/models/music_song_tap_queue_scope.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/on_device_music_entry.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_library_search.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_local_source.dart';
import 'package:clipious/music/services/music_library_search_preferences.dart';
import 'package:clipious/music/services/music_online_recents.dart';
import 'package:clipious/music/services/music_recording_matcher.dart'
    show musicRecordingLabel;
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/music/views/components/music_artist_link_actions.dart';
import 'package:clipious/music/views/components/music_alternate_upload_button.dart';
import 'package:clipious/music/views/components/community_music_artwork.dart';
import 'package:clipious/music/views/components/music_catalog_description.dart';
import 'package:clipious/music/views/components/music_artist_mix_picker.dart';
import 'package:clipious/music/views/components/music_collection_panes.dart';
import 'package:clipious/music/views/components/music_collection_sort_menu.dart';
import 'package:clipious/music/views/components/music_fast_scroll.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_home_playlists.dart';
import 'package:clipious/music/views/components/music_song_artists.dart';
import 'package:clipious/music/views/components/music_song_row_swipe.dart';
import 'package:clipious/music/views/components/music_song_hold.dart';
import 'package:clipious/music/views/components/music_song_selection_bar.dart';
import 'package:clipious/music/views/components/music_saved_song_removal.dart';
import 'package:clipious/music/views/components/music_artist_alias_dialog.dart';
import 'package:clipious/music/views/components/music_library_search_results.dart';
import 'package:clipious/music/views/components/music_offline_recovery.dart';
import 'package:clipious/music/views/components/music_online_recents_button.dart';
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/music/views/components/music_playback_backup_button.dart';
import 'package:clipious/music/views/components/music_screen_privacy.dart';
import 'package:clipious/music/views/components/music_selection_feedback.dart';
import 'package:clipious/music/views/components/music_browse_preload.dart';
import 'package:clipious/music/views/components/music_selection_row.dart';
import 'package:clipious/music/views/components/music_playlist_recommendation_toggle.dart';
import 'package:clipious/music/views/components/music_playlist_resume.dart';
import 'package:clipious/music/views/components/music_playlist_repair.dart';
import 'package:clipious/music/views/components/music_playlist_hidden_songs.dart';
import 'package:clipious/music/views/components/music_sound_sheet.dart';
import 'package:clipious/music/views/components/music_playlist_overlap_shelf.dart';
import 'package:clipious/music/views/components/music_status_title.dart';
import 'package:clipious/music/views/components/music_tab_header.dart';
import 'package:clipious/music/views/components/music_track_results.dart';
import 'package:clipious/search/views/components/voice_search_field.dart';
import 'package:clipious/network/content_link.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/player/views/components/sponsor_skip_notice.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/player/views/components/video_retry_notice.dart';
import 'package:clipious/player/views/components/playlist_loading_notice.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/playlists/views/components/playlist_information.dart';
import 'package:clipious/recommendations/candidate_sources.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/router.dart';
import 'package:clipious/search/views/components/pasted_link_dialog.dart';
import 'package:clipious/search/views/components/search_suggestions_panel.dart';
import 'package:clipious/service.dart' show VideoLoadObserver;
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart' show browsingCountry;
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import '../../models/music_layout.dart';
import 'package:clipious/utils.dart'
    show DeviceType, getDeviceType, selectKeyShortcuts;
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/videos/models/db/progress.dart'
    show musicHistoryPrivacyRevision;
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/views/components/offline_video_thumbnail.dart';
import 'package:clipious/videos/views/components/video_watch_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, listEquals, setEquals;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';

import '../components/music_offline_filter.dart';
import '../components/music_pagination_boundary.dart';
import 'music_artist_search.dart';

enum MusicSearchSource { online, library }

typedef _SelectableSong = ({Object id, Video video});

typedef _ResolveSong = Future<void> Function(bool Function() current);

/// Connects the route's resolver to the tap that owns its playback request.
/// The resolver runs in the caller's selection scope, even after a slow push.
class MusicSongLaunch {
  final _resolver = Completer<_ResolveSong?>();
  bool _returningToSource = false;
  bool _accepted = false;
  VoidCallback? _onAbandon;
}

final _musicLog = Logger('MusicScreen');

String? get _searchCountry => db.getSettings(browsingCountry)?.value;

class _OnlineSearchListing {
  _OnlineSearchListing(this.query, this.type,
      {required this.paginated, required this.verifiedSongsOnly, this.backup})
      : country = _searchCountry,
        proxy = NetworkProxy.instance.config;

  final String query;
  final MusicCatalogSearchType type;
  final bool paginated;
  final bool verifiedSongsOnly;
  bool submittedByUser = false;
  late final spelling = MusicSongSearchMatcher(query);
  String? correction;
  final Server? backup;
  InstanceActivityPreference? retryBackupPreference;
  List<Server>? eligibleBackups;

  Server? get retryBackup {
    final current = backup;
    final eligible = eligibleBackups;
    if (current == null || eligible == null) return current;
    return eligible
        .where((server) => server.accountId == current.accountId)
        .firstOrNull;
  }

  Iterable<Server> get retryBackups {
    final current = backup;
    final eligible = eligibleBackups ?? const <Server>[];
    return current == null
        ? eligible
        : eligible.where((server) =>
            server.accountId != current.accountId &&
            !InstanceActivityPreferences.sameOrigin(server, current));
  }

  final String? country;
  final SocksProxyConfig proxy;
  final hits = <MusicCatalogSearchHit>[];
  List<MusicCatalogSearchHit> preview = const [];
  DateTime? _cachedUntil;
  int? _cachePrivacyRevision;
  Timer? _previewExpiry;
  final _seenHits = <String>{};
  final _seenRaw = <String>{};
  int nextPage = 1;
  int _unidentifiedPages = 0;
  int emptyVisiblePages = 0;
  int get maxEmptyVisiblePages => type == MusicCatalogSearchType.albums ? 2 : 3;
  bool hasMore = true;
  bool retired = false;
  Object? failure;
  HttpRequestCancellation? pending;

  bool get connectionCurrent =>
      !retired &&
      country == _searchCountry &&
      !NetworkProxy.instance.isChanging &&
      identical(proxy, NetworkProxy.instance.config);

  bool get canAutoPage =>
      pending == null &&
      !hasPreview &&
      failure == null &&
      emptyVisiblePages < maxEmptyVisiblePages;

  Duration? get cacheRemaining => _cachedUntil?.difference(DateTime.now());
  bool get hasPreview =>
      preview.isNotEmpty &&
      (_cachedUntil == null ||
          (_cachedUntil!.isAfter(DateTime.now()) &&
              !db.musicHistoryRecordingPaused &&
              _cachePrivacyRevision == musicHistoryPrivacyRevision.value));

  void cancelPending() {
    pending?.cancel();
    pending = null;
  }

  void leaveViewport() {
    // A submitted query belongs to the retained Search page. Only an append
    // depends on the viewport still being active.
    if (nextPage > 1) cancelPending();
    discardPreview();
  }

  void discardPreview() {
    _previewExpiry?.cancel();
    _previewExpiry = null;
    _cachedUntil = null;
    _cachePrivacyRevision = null;
    preview = const [];
  }

  List<MusicCatalogSearchHit> _songMatchesFirst(
      List<MusicCatalogSearchHit> rows) {
    if (!submittedByUser ||
        !paginated ||
        type != MusicCatalogSearchType.songs ||
        nextPage != 1 ||
        rows.length < 2 ||
        !spelling.enabled) {
      return rows;
    }
    final exact = <MusicCatalogSearchHit>[];
    final close = <MusicCatalogSearchHit>[];
    final other = <MusicCatalogSearchHit>[];
    for (final hit in rows) {
      if (hit is MusicCatalogSongHit) {
        final distance =
            spelling.songDistance(hit.track.title, hit.track.artists);
        if (distance != null) {
          (distance == 0 ? exact : close).add(hit);
          continue;
        }
      }
      other.add(hit);
    }
    return close.isEmpty ? rows : [...exact, ...close, ...other];
  }

  void publishPreview(List<MusicCatalogSearchHit> hits,
      {Duration? cacheLifetime, VoidCallback? onExpiry}) {
    if (cacheLifetime != null &&
        (cacheLifetime <= Duration.zero ||
            hasPreview ||
            db.musicHistoryRecordingPaused)) {
      return;
    }
    final seen = {..._seenHits};
    final rows = [
      for (final hit in hits)
        if (seen.add(hit.key)) hit
    ];
    if (rows.isEmpty) return;
    discardPreview();
    preview = _songMatchesFirst(rows);
    if (cacheLifetime != null) {
      _cachedUntil = DateTime.now().add(cacheLifetime);
      _cachePrivacyRevision = musicHistoryPrivacyRevision.value;
      _previewExpiry = Timer(cacheLifetime, () {
        discardPreview();
        onExpiry?.call();
      });
    }
  }

  void retireFilteredPage() {
    cancelPending();
    discardPreview();
    emptyVisiblePages = 0;
  }

  void accept(MusicCatalogSearchPage page, {required bool showHidden}) {
    discardPreview();
    final added = paginated
        ? page.hits.where((hit) => _seenHits.add(hit.key)).toList()
        : page.hits;
    hits.addAll(_songMatchesFirst(added));
    if (paginated) {
      final addsVisible = added.any((hit) => hit is! MusicCatalogSongHit) ||
          musicTrackResults(
            [
              for (final hit in added.whereType<MusicCatalogSongHit>())
                hit.track
            ],
            showHidden: showHidden,
          ).visible.isNotEmpty;
      emptyVisiblePages = addsVisible ? 0 : emptyVisiblePages + 1;
    }
    final rawSize = _seenRaw.length;
    _seenRaw.addAll(page.rawKeys);
    final madeProgress = _seenRaw.length > rawSize;
    // A raw page can consist entirely of entries without usable identities.
    // Permit those pages to advance, but bound a stream of unprovable progress.
    _unidentifiedPages = page.rawKeys.isEmpty ? _unidentifiedPages + 1 : 0;
    hasMore = hasMore &&
        page.rawCount > 0 &&
        (madeProgress || (page.rawKeys.isEmpty && _unidentifiedPages < 3));
    nextPage++;
    failure = null;
  }
}

String? _topicSearchQuery(String? name) {
  final query = musicTopicArtistName(name);
  return query == null || ContentLink.completeWebAddress(query) != null
      ? null
      : query;
}

class _ArtistOverviewNotFound implements Exception {
  const _ArtistOverviewNotFound(
      this.session, this.server, this.proxyRevision, this.query);

  final AppState session;
  final Server? server;
  final int proxyRevision;
  final String? query;
}

class _ArtistPageProgress {
  final _sourcePages = <String>{};
  int _emptyPages = 0;

  bool get canLoadAutomatically => _emptyPages < 3;

  bool accept(String? sourceSignature,
      {required bool hadItems, required bool addedItems}) {
    _emptyPages = addedItems ? 0 : _emptyPages + 1;
    return sourceSignature != null
        ? _sourcePages.add(sourceSignature)
        : !hadItems || addedItems;
  }
}

class _ArtistReleaseListing {
  _ArtistReleaseListing(
      MusicArtistPage page, this.requestedArtistId, this.server,
      {required this.fromSong})
      : uploads = page.songs,
        artist = page.artist,
        topicRecentUploads = page.topicRecentUploads;

  final String requestedArtistId;
  final bool fromSong;
  final MusicArtist artist;
  bool get recordingsOnly =>
      fromSong && artist.id == requestedArtistId && topicRecentUploads != null;
  final Server? server;
  final proxy = NetworkProxy.instance.config;
  bool retired = false;
  final uploadProgress = _ArtistPageProgress();
  final releaseProgress = _ArtistPageProgress();
  List<MusicTrack> uploads;
  final List<MusicTrack>? topicRecentUploads;
  bool _showsRecentUploads = false;
  List<MusicTrack> get visibleUploads => !uploadsPrepared && uploads.isEmpty
      ? topicRecentUploads ?? uploads
      : uploads;
  bool get showsRecentUploads => !uploadsPrepared && uploads.isEmpty
      ? topicRecentUploads?.isNotEmpty == true
      : _showsRecentUploads;
  bool topicUploadsUnavailable = false;
  MusicArtistUploadsLoader? loadMoreUploadsPlaylist;
  final requestedUploadContinuations = <String>{};
  String? uploadContinuation;
  bool uploadsLoading = false;
  bool uploadsFailed = false;
  Object? uploadsFailure;
  bool uploadsPrepared = false;
  final releases = <String, MusicCollection>{};
  final requestedContinuations = <String>{};
  String? continuation;
  bool prepared = false;
  bool loading = false;
  bool failed = false;
  int pageRevision = 0;

  void retirePendingPages() {
    pageRevision++;
    if (continuation != null) loading = false;
    if (uploadContinuation != null || loadMoreUploadsPlaylist != null) {
      uploadsLoading = false;
    }
  }
}

@RoutePage()
class MusicScreen extends StatefulWidget {
  final String? videoId;
  final List<MusicArtistCredit> artistCredits;
  final List<Video> queue;
  final String? queueTitle;
  final MusicCardOrigin? cardOrigin;
  final MusicSongLaunch? songLaunch;
  final int startIndex;
  final String? playlistId;
  final bool publicPlaylist;
  final String? artistId;
  final String? artistName;
  final bool artistFromSong;
  final String? initialQuery;
  final MusicCatalogSearchType initialSearchType;
  final bool initialMusicOnly;
  final bool embedded;
  final Duration startAt;

  const MusicScreen(
      {super.key,
      this.videoId,
      this.artistCredits = const [],
      this.queue = const [],
      this.queueTitle,
      this.cardOrigin,
      this.songLaunch,
      this.startIndex = 0,
      this.playlistId,
      this.publicPlaylist = false,
      this.artistId,
      this.artistName,
      this.artistFromSong = false,
      this.initialQuery,
      this.initialSearchType = MusicCatalogSearchType.songs,
      this.initialMusicOnly = false,
      this.startAt = Duration.zero,
      this.embedded = false});

  static Widget tvAudio({Video? video, DownloadedVideo? offlineVideo}) =>
      _MusicTvAudio(video: video, offlineVideo: offlineVideo);

  static Future<void> resumeSuspendedOnTv(
      BuildContext context, PlayerCubit source) async {
    if (source.suspendedMusicSession == null) return;
    final revision = source.suspendedMusicRevision.value;
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => _MusicTvPlayer(
              videos: const [],
              resumeSuspended: (player) async =>
                  !source.isClosed &&
                  source.suspendedMusicRevision.value == revision &&
                  await player.resumeSuspendedMusic(),
            )));
  }

  static Future<void> openSongFromRow(BuildContext context,
      {required List<Video> queue,
      required String queueTitle,
      required int startIndex,
      required MusicSelectionOccurrence occurrence,
      MusicCardOrigin? cardOrigin}) {
    final player = context.read<PlayerCubit?>();
    final song = queue[startIndex];
    if (player?.ownsAudioDecoder == true) {
      // The tap supplies a concrete recording. Start it on the engine owner
      // before presenting the player so Back cannot strand a route resolver.
      final selected = assignPlaybackQueueIds(queue)[startIndex];
      return selectMusicRow(
          context,
          MusicSelectionOccurrence(
              source: occurrence.source,
              id: occurrence.id,
              title: occurrence.title,
              entry: selected),
          (current) => playResultSong(context, selected,
              queueTitle: queueTitle,
              cardOrigin: cardOrigin,
              isCurrent: current));
    }
    final router = context.router;
    final source = ModalRoute.of(context);
    var launching = false;
    return selectMusicRow(context, occurrence, (current) async {
      final launch = MusicSongLaunch();
      var abandoned = false;
      launch._onAbandon = () {
        abandoned = true;
        if (current()) player?.cancelPendingMusicSelection();
      };
      launching = true;
      final popped = router.push<void>(MusicRoute(
          videoId: song.videoId,
          artistCredits: song.musicMetadata?.artistCredits ?? const [],
          queue: queue,
          queueTitle: queueTitle,
          cardOrigin: cardOrigin,
          startIndex: startIndex,
          songLaunch: launch));
      var closed = false;
      final closing = popped.then((_) {
        closed = true;
        launching = false;
        if (!launch._resolver.isCompleted) launch._resolver.complete(null);
        if (!launch._returningToSource && current()) {
          if (launch._accepted) {
            player?.dismissMusicOpeningPlayer(minimize: false);
          } else {
            player?.cancelPendingMusicSelection();
          }
        }
      });
      final resolve = await Future.any<_ResolveSong?>([
        launch._resolver.future,
        closing.then((_) => null),
      ]);
      if (resolve != null && !abandoned && current()) {
        await resolve(() =>
            !abandoned &&
            current() &&
            (!closed || launch._accepted || launch._returningToSource));
      }
      if (isTv) await closing;
    },
        opensRoute: true,
        isCurrent: () => launching || source?.isCurrent != false);
  }

  static void openSongArtist(BuildContext context, MusicArtistCredit credit) {
    _openArtistDestination(context,
        artistId: credit.id,
        artistName: credit.name,
        television: false,
        fromPlayer: false);
  }

  static void openPlayingArtist(BuildContext context, String id,
      {required bool television, String? artistName}) {
    _openArtistDestination(context,
        television: television, artistId: id, artistName: artistName);
  }

  static void openPlayingArtistSearch(BuildContext context, String name,
      {required bool television, bool fromSong = false}) {
    _openArtistDestination(context,
        television: television, artistName: name, fromSong: fromSong);
  }

  static void _openArtistDestination(BuildContext context,
      {required bool television,
      String? artistId,
      String? artistName,
      bool fromPlayer = true,
      bool fromSong = true}) {
    final searching = artistId == null;
    final topic = searching ? _topicSearchQuery(artistName) : null;
    final query = searching ? topic ?? artistName?.trim() : null;
    if (searching &&
        (query == null ||
            query.isEmpty ||
            ContentLink.completeWebAddress(query) != null)) {
      return;
    }
    final initialSearchType = searching && topic == null
        ? MusicCatalogSearchType.artists
        : MusicCatalogSearchType.songs;
    if (television) {
      unawaited(_openPlayingSource(
          context,
          MusicScreen(
            artistId: artistId,
            artistName: artistName,
            artistFromSong: fromSong,
            initialMusicOnly: topic != null,
            initialQuery: query,
            initialSearchType: initialSearchType,
          ),
          television: true,
          restoreFocus: true));
    } else {
      // The phone player overlays Main's nested pages as their sibling.
      final router = context.router;
      final pages = fromPlayer
          ? router.root.innerRouterOf<StackRouter>(MainRoute.name) ?? router
          : router;
      if (fromPlayer) context.read<PlayerCubit>().showMiniPlayer();
      final current = pages.current.args;
      if (fromSong &&
          current is MusicRouteArgs &&
          current.artistFromSong &&
          current.artistId == artistId &&
          current.initialQuery == query &&
          current.initialSearchType == initialSearchType) {
        final key = current.key;
        if (key is GlobalKey<MusicScreenState> &&
            (key.currentState?._atSongArtistDestination ?? true)) {
          return;
        }
      }
      unawaited(pages.push<void>(MusicRoute(
        key: fromSong ? GlobalKey<MusicScreenState>() : null,
        artistId: artistId,
        artistName: artistName,
        artistFromSong: fromSong,
        initialMusicOnly: topic != null,
        initialQuery: query,
        initialSearchType: initialSearchType,
      )));
    }
  }

  /// Cover the player with a browsable route while keeping its decoder mounted.
  static Future<void> openPlayingSource(BuildContext context, Widget page,
          {required bool television}) =>
      _openPlayingSource(context, page, television: television);

  static Future<void> _openPlayingSource(BuildContext context, Widget page,
      {required bool television, bool restoreFocus = false}) async {
    final app = context.read<AppCubit>();
    final session = app.state;
    if (session.globalLoading ||
        session.sessionRecoveryRequired ||
        session.profileId != db.profileId) {
      return;
    }
    final player = context.read<PlayerCubit>();
    final focus = restoreFocus ? FocusManager.instance.primaryFocus : null;
    final source = ModalRoute.of(context);
    final destination = _PlayingMusicSourceRoute(
        page, player, app, session, context.read<SettingsCubit?>());
    await Navigator.of(context, rootNavigator: !television)
        .push<void>(destination);
    if (focus == null || focus is FocusScopeNode) return;

    // Wait until the closing route has released focus.
    await destination.completed;
    await WidgetsBinding.instance.endOfFrame;
    if (context.mounted &&
        source?.isCurrent != false &&
        focus.context?.mounted == true &&
        focus.canRequestFocus &&
        !app.isClosed &&
        _samePlayingSourceSession(app.state, session)) {
      focus.requestFocus();
    }
  }

  static Future<void> openDeviceCollection(BuildContext context, Widget page) =>
      ModalRoute.of(context) is _PlayingMusicSourceRoute
          ? openPlayingSource(context, page, television: isTv)
          : Navigator.of(context)
              .push<void>(MaterialPageRoute(builder: (_) => page));

  static Future<void> _openTvPlayer(
      BuildContext context, _MusicTvPlayer page) async {
    final owner = context.read<PlayerCubit?>();
    if (owner != null &&
        owner.ownsAudioDecoder &&
        (page.songTap ||
            page.resultSong ||
            owner.ownsOriginatingMusicSelection)) {
      return _presentTvMusicSelection(context, owner, page.presentation(owner),
          () => page.startSelection(owner));
    }
    final origin = page.songTap ? owner : null;
    final pending = origin?.musicSelectionFeedback.value;
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => page));
    // Platforms without an engine decoder release this route-owned player.
    if (origin != null &&
        !origin.isClosed &&
        pending != null &&
        !pending.failed &&
        identical(origin.musicSelectionFeedback.value, pending)) {
      origin.cancelPendingMusicSelection();
    }
  }

  static Future<void> _presentTvMusicSelection(BuildContext context,
      PlayerCubit owner, Widget page, Future<void> Function() start) async {
    final selected = owner.musicSelectionFeedback.value?.occurrence;
    final popped = Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => page));
    await Future.wait<void>([
      start(),
      popped.then((_) {
        if (selected != null &&
            !owner.isClosed &&
            identical(
                owner.musicSelectionFeedback.value?.occurrence, selected)) {
          owner.dismissMusicOpeningPlayer(minimize: false);
        }
      })
    ], eagerError: true);
  }

  /// Replay the exact saved rendition, including older downloads without
  /// online substitution provenance.
  static Future<void> playLegacyMusicDownload(
      BuildContext context, DownloadedVideo download) async {
    final saved = db.getDownloadByVideoId(download.videoId);
    if (saved == null ||
        saved.profileId != db.profileId ||
        !saved.downloadComplete ||
        saved.downloadFailed ||
        saved.storageFailed ||
        saved.authenticationRequired ||
        musicDownloadFingerprint(saved) != musicDownloadFingerprint(download)) {
      throw StateError('Selected download is unavailable');
    }
    final owner = context.read<PlayerCubit?>();
    if (!isTv) {
      return owner!.playOfflineVideos([saved], fromMusic: true);
    }
    if (owner != null &&
        owner.ownsAudioDecoder &&
        owner.ownsOriginatingMusicSelection) {
      return _presentTvMusicSelection(
          context,
          owner,
          TvPlayerScreen.download(
              download: saved, fromMusic: true, musicOwner: owner),
          () => owner.playOfflineVideos([saved], fromMusic: true));
    }
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) =>
            TvPlayerScreen.download(download: saved, fromMusic: true)));
  }

  static Future<void> playSongOnTvInstance(
      BuildContext context, Video song, Server choice,
      {required bool Function() isCurrent}) async {
    final source = ModalRoute.of(context);
    final session = MusicLibrarySession(context.read<AppCubit>());
    bool current() =>
        context.mounted &&
        source?.isActive != false &&
        session.isCurrent &&
        isCurrent();
    if (!current()) return;
    if (source is! _PlayingMusicSourceRoute) {
      await _openTvPlayer(
          context,
          _MusicTvPlayer(
            videos: [song],
            resultSong: true,
            resultSongIsCurrent: current,
            playbackInstance: choice,
          ));
      return;
    }

    final player = context.read<PlayerCubit>();
    final generation = player.playlistGeneration;
    final presentation = player.musicSelectionPresentationRevision;
    await player.playVideoOnInstance(song, choice,
        expectedGeneration: player.playbackInstanceChoiceGeneration,
        audio: true,
        isCurrent: current);
    if (current() &&
        source.isCurrent &&
        player.musicSelectionPresentationRevision == presentation &&
        player.playlistGeneration != generation &&
        player.state.currentlyPlaying?.videoId == song.videoId) {
      source.navigator!.pop();
    }
  }

  static Future<void> playPlaylistEntryOnInstance(
      BuildContext context, List<Video> videos, Video verified, Server choice,
      {required PlaylistReference reference,
      required int startIndex,
      required int expectedGeneration,
      required bool Function() isCurrent,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix}) async {
    final source = ModalRoute.of(context);
    final session = MusicLibrarySession(context.read<AppCubit>());
    bool current() =>
        context.mounted &&
        source?.isActive != false &&
        session.isCurrent &&
        reference.matchesOwner(db) &&
        isCurrent();
    if (!current() || startIndex < 0 || startIndex >= videos.length) return;
    final selected = videos[startIndex];
    if (selected.videoId != verified.videoId) return;
    final queue = [...videos];
    queue[startIndex] = verified.copyWith(
        queueEntryId: selected.queueEntryId,
        index: selected.index,
        indexId: selected.indexId);
    if (isTv && source is! _PlayingMusicSourceRoute) {
      await _openTvPlayer(
          context,
          _MusicTvPlayer(
            videos: queue,
            reference: reference,
            playlistLoader: playlistLoader,
            continueMix: continueMix,
            startIndex: startIndex,
            collectionDetail: true,
            resultSong: true,
            resultSongIsCurrent: current,
            playbackInstance: choice,
          ));
      return;
    }

    final player = context.read<PlayerCubit>();
    final occurrence = player.playbackOccurrenceRevision;
    final presentation = player.musicSelectionPresentationRevision;
    await player.playPlaylistOnInstance(queue, choice,
        reference: reference,
        playlistLoader: playlistLoader,
        continueMix: continueMix,
        startIndex: startIndex,
        expectedGeneration: expectedGeneration,
        audio: true,
        isCurrent: current);
    if (current() &&
        source is _PlayingMusicSourceRoute &&
        source.isCurrent &&
        player.musicSelectionPresentationRevision == presentation &&
        player.playbackOccurrenceRevision != occurrence &&
        player.state.currentQueueId == playbackQueueId(queue[startIndex])) {
      source.navigator!.pop();
    }
  }

  static Future<void> playLocalTracks(
      BuildContext context, List<LocalMusicTrack> tracks,
      {int startIndex = 0,
      String? queueTitle,
      bool songTap = false,
      bool collectionDetail = false}) async {
    if (tracks.isEmpty || startIndex < 0 || startIndex >= tracks.length) return;
    final route = ModalRoute.of(context);
    if (isTv && route is! _PlayingMusicSourceRoute) {
      await _openTvPlayer(
          context,
          _MusicTvPlayer(
              videos: const [],
              localTracks: tracks,
              queueTitle: queueTitle,
              startIndex: startIndex,
              songTap: songTap,
              collectionDetail: collectionDetail));
    } else {
      final player = context.read<PlayerCubit>();
      final failure = route is _PlayingMusicSourceRoute
          ? player.musicSelectionFailureRevision.value
          : null;
      final generation = songTap && route is _PlayingMusicSourceRoute
          ? player.playlistGeneration
          : null;
      final presentation = player.musicSelectionPresentationRevision;
      await player.playLocalMusic(tracks,
          startIndex: startIndex,
          queueTitle: queueTitle,
          songTap: songTap,
          collectionDetail: collectionDetail);
      if (route is _PlayingMusicSourceRoute &&
          context.mounted &&
          !player.isClosed &&
          route.isCurrent &&
          player.musicSelectionFailureRevision.value == failure &&
          player.musicSelectionPresentationRevision == presentation &&
          (generation == null || player.playlistGeneration != generation) &&
          player.isLocalMusicSession &&
          localMusicTrackId(player.state.currentQueueId ?? '') ==
              tracks[startIndex].playbackId) {
        route.navigator!.pop();
      }
    }
  }

  static Future<void> playOnDeviceTracks(
          BuildContext context, List<OnDeviceMusicEntry> tracks,
          {int startIndex = 0,
          String? queueTitle,
          bool songTap = false,
          bool retainQueueOrder = false,
          bool Function()? isCurrent}) =>
      _playOnDeviceTracks(context, tracks,
          startIndex: startIndex,
          queueTitle: queueTitle,
          songTap: songTap,
          retainQueueOrder: retainQueueOrder,
          isCurrent: isCurrent);

  static Future<void> playOnDeviceResultSong(
          BuildContext context, OnDeviceMusicEntry song,
          {String? queueTitle, bool Function()? isCurrent}) =>
      _playOnDeviceTracks(context, [song],
          startIndex: 0,
          queueTitle: queueTitle,
          songTap: true,
          isCurrent: isCurrent,
          resultSong: true);

  static Future<void> _playOnDeviceTracks(
      BuildContext context, List<OnDeviceMusicEntry> tracks,
      {required int startIndex,
      String? queueTitle,
      required bool songTap,
      bool resultSong = false,
      bool retainQueueOrder = false,
      bool Function()? isCurrent}) async {
    if (startIndex < 0 ||
        startIndex >= tracks.length ||
        isCurrent?.call() == false) {
      return;
    }
    final route = ModalRoute.of(context);
    if (isTv && route is! _PlayingMusicSourceRoute) {
      await _openTvPlayer(
          context,
          _MusicTvPlayer(
              videos: const [],
              onDeviceTracks: tracks,
              onDeviceMusicIsCurrent: isCurrent,
              retainOnDeviceQueueOrder: retainQueueOrder,
              resultSong: resultSong,
              queueTitle: queueTitle,
              startIndex: startIndex,
              songTap: songTap));
      return;
    }
    final player = context.read<PlayerCubit>();
    final failure = player.musicSelectionFailureRevision.value;
    final generation = songTap && route is _PlayingMusicSourceRoute
        ? player.playlistGeneration
        : null;
    final presentation = player.musicSelectionPresentationRevision;
    if (resultSong) {
      await player.playOnDeviceResultSong(tracks.single,
          queueTitle: queueTitle, isCurrent: isCurrent);
    } else {
      await player.playOnDeviceMusic(tracks,
          startIndex: startIndex,
          queueTitle: queueTitle,
          retainQueueOrder: retainQueueOrder,
          songTap: songTap,
          isCurrent: isCurrent);
    }
    if (route is! _PlayingMusicSourceRoute ||
        !context.mounted ||
        player.isClosed ||
        !route.isCurrent ||
        isCurrent?.call() == false ||
        player.musicSelectionFailureRevision.value != failure ||
        player.musicSelectionPresentationRevision != presentation ||
        (generation != null && player.playlistGeneration == generation) ||
        player.state.mediaEvent.state == MediaState.error) {
      return;
    }
    final playing = player.state.offlineCurrentlyPlaying;
    final chosen = tracks[startIndex];
    if (playing == null) return;
    final track = chosen.deviceTrack;
    final matches = track != null
        ? localMusicTrackId(playing.videoId) == track.playbackId
        : playing.videoId == chosen.download!.videoId &&
            playing.explicitMusicDownload ==
                musicDownloadFileFingerprint(
                    chosen.download!, chosen.downloadFileProof!);
    if (matches) route.navigator!.pop();
  }

  static Future<void> playResultSong(BuildContext context, Video song,
          {String? queueTitle,
          MusicCardOrigin? cardOrigin,
          Duration startAt = Duration.zero,
          bool Function()? isCurrent}) =>
      _playTracks(context, [_songEntry(song)],
          queueTitle: queueTitle,
          cardOrigin: cardOrigin,
          startAt: startAt,
          songTap: true,
          resultSong: true,
          isCurrent: isCurrent);

  static Future<void> playPlaylistRowFromMenu(
      BuildContext context,
      PlaylistReference source,
      String occurrenceId,
      String videoId,
      Future<void> Function() play) {
    final player = context.read<PlayerCubit?>();
    if (player != null &&
        player.state.videos.isNotEmpty &&
        player.isSkippedMusicVersionTarget(occurrenceId, videoId,
            playlist: source)) {
      return player.state.currentQueueId == occurrenceId
          ? player.retryCurrentVideo()
          : player.selectQueueOccurrence(occurrenceId);
    }
    return play();
  }

  static Future<void> playTracks(BuildContext context, List<Video> videos,
          {PlaylistReference? reference,
          MusicMixContinuation? continueMix,
          PlaylistReference? recommendationSource,
          String? queueTitle,
          MusicCardOrigin? cardOrigin,
          int? startIndex,
          Duration startAt = Duration.zero,
          bool shuffleOnce = false,
          bool songTap = false,
          bool collectionDetail = false}) =>
      _playTracks(context, videos.map(_songEntry).toList(),
          reference: reference,
          continueMix: continueMix,
          recommendationSource: recommendationSource,
          queueTitle: queueTitle,
          cardOrigin: cardOrigin,
          startIndex: startIndex,
          startAt: startAt,
          shuffleOnce: shuffleOnce,
          songTap: songTap,
          collectionDetail: collectionDetail);

  static bool _playableCollectionEntry(Video video) =>
      !video.filtered && !video.filterHide && video.isUpcoming != true;

  static Future<void> playCollectionTracks(
      BuildContext context, List<Video> videos,
      {required String queueTitle,
      int? startIndex,
      bool shuffle = false,
      bool songTap = false,
      bool collectionDetail = false,
      List<PlaylistReference?>? recommendationSources,
      bool Function()? isCurrent,
      bool Function()? isTvQueueCurrent}) async {
    if (isCurrent?.call() == false) return;
    if (startIndex != null) {
      RangeError.checkValidIndex(startIndex, videos, 'startIndex');
      if (!_playableCollectionEntry(videos[startIndex])) return;
    }
    if (recommendationSources != null &&
        recommendationSources.length != videos.length) {
      throw ArgumentError(
          'Collection tracks and source references must align.');
    }
    final rows = [
      for (final (index, video) in videos.indexed)
        if (_playableCollectionEntry(video))
          (video: _songEntry(video), source: recommendationSources?[index]),
    ];
    if (rows.isEmpty) return;
    final playableStart = startIndex == null
        ? 0
        : videos.take(startIndex).where(_playableCollectionEntry).length;
    List<Video> tracks() => [for (final row in rows) row.video];
    List<PlaylistReference?>? sources() => recommendationSources == null
        ? null
        : [for (final row in rows) row.source];
    if (ModalRoute.of(context) is _PlayingMusicSourceRoute) {
      if (shuffle && startIndex == null) rows.shuffle();
      return _playTracks(context, tracks(),
          queueTitle: queueTitle,
          startIndex: playableStart,
          startAt: Duration.zero,
          isCurrent: isCurrent,
          songTap: songTap,
          collectionDetail: collectionDetail,
          recommendationSources: sources(),
          useCollectionQueue: true);
    }
    if (!isTv) {
      await context.read<PlayerCubit>().playMusicCollectionQueue(tracks(),
          queueTitle: queueTitle,
          startIndex: playableStart,
          shuffle: shuffle && startIndex == null,
          songTap: songTap,
          collectionDetail: collectionDetail,
          isCurrent: isCurrent,
          recommendationSources: sources());
      return;
    }
    final session = MusicLibrarySession(context.read<AppCubit>());
    if (!session.isCurrent) return;
    // A retry starts with the same collection order as the original request.
    if (shuffle && startIndex == null) rows.shuffle();
    final playable = tracks();
    final alignedSources = sources();
    await _openTvPlayer(
        context,
        _MusicTvPlayer(
            videos: playable,
            startIndex: playableStart,
            songTap: songTap,
            collectionDetail: collectionDetail,
            collectionQueue: (
              title: queueTitle,
              startIndex: startIndex == null ? null : playableStart,
              isCurrent: () =>
                  session.isCurrent &&
                  (startIndex == null || isCurrent?.call() != false) &&
                  isTvQueueCurrent?.call() != false,
              recommendationSources: alignedSources,
            )));
  }

  static Future<void> playSongRadio(BuildContext context, Video seed,
      {required bool inPlayer, required bool Function() isCurrent}) async {
    final route = ModalRoute.of(context);
    bool current() =>
        context.mounted && route?.isActive != false && isCurrent();
    if (!current()) return;
    final queueTitle = AppLocalizations.of(context)!
        .musicRadioTitle(seed.musicMetadata!.title);

    if (isTv && !inPlayer && route is! _PlayingMusicSourceRoute) {
      return _openTvPlayer(
          context,
          _MusicTvPlayer(
            videos: [seed],
            queueTitle: queueTitle,
            songTap: true,
            resultSong: true,
            resultSongIsCurrent: current,
            songRadio: true,
          ));
    }

    final player = context.read<PlayerCubit>();
    final generation = player.playlistGeneration;
    final presentation = player.musicSelectionPresentationRevision;
    if (player.canKeepMountedMusicSongRadioSeed(seed)) {
      await player.playMusicSongRadio(seed,
          queueTitle: queueTitle, isCurrent: current);
      if (!isTv &&
          current() &&
          player.musicSelectionPresentationRevision == presentation &&
          player.playlistGeneration != generation &&
          player.state.isMini) {
        player.showBigPlayer();
      }
    } else {
      await selectMusicRow(
        context,
        MusicSelectionOccurrence(
          source: ('song-radio', route),
          id: playbackQueueId(seed),
          title: seed.musicMetadata!.title,
          entry: seed,
        ),
        (ownsRequest) => player.playMusicSongRadio(seed,
            queueTitle: queueTitle, isCurrent: ownsRequest),
        isCurrent: current,
      );
    }
    if (route is _PlayingMusicSourceRoute &&
        current() &&
        route.isCurrent &&
        !player.isClosed &&
        player.musicSelectionPresentationRevision == presentation &&
        player.playlistGeneration != generation &&
        player.isCurrentMusicSongRadioSeed(seed)) {
      route.navigator?.pop();
    }
  }

  static Future<void> playSeededMix(BuildContext context, Video seed,
      {required bool inPlayer, required bool Function() isCurrent}) async {
    final locals = AppLocalizations.of(context)!;
    return _startMix(context,
        inPlayer: inPlayer,
        isCurrent: isCurrent,
        loadingLabel: locals.musicStartingMix,
        unavailableLabel: locals.musicMixUnavailable,
        tvPreview: [seed],
        play: (player, current) => player.playMusicMix(seed,
            keepMountedSeed: inPlayer,
            queueTitle: locals.musicSeededMixTitle(seed.musicMetadata!.title),
            catalog: musicCatalogService,
            loadCandidates: (isCurrent) => musicCatalogService.getRelatedToSong(
                seed,
                includePlaybackWindow: true,
                isCurrent: isCurrent),
            isCurrent: current));
  }

  static Future<void> _startMix(BuildContext context,
      {required bool inPlayer,
      required bool Function() isCurrent,
      required String loadingLabel,
      required String unavailableLabel,
      List<Video> tvPreview = const [],
      required Future<bool?> Function(PlayerCubit, bool Function())
          play}) async {
    final route = ModalRoute.of(context);
    bool current() => isCurrent() && route?.isActive != false;
    Future<bool?> start(PlayerCubit player) async {
      try {
        return await play(player, current);
      } catch (error) {
        _musicLog.fine('Could not start Music mix (${error.runtimeType})');
        return false;
      }
    }

    if (isTv && !inPlayer && route is! _PlayingMusicSourceRoute) {
      await Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => _MusicTvPlayer(videos: tvPreview, startMix: start)));
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(
        duration: const Duration(seconds: 2), content: Text(loadingLabel)));
    final started = await start(context.read<PlayerCubit>());
    if (started == false && current() && messenger?.mounted == true) {
      messenger!.showSnackBar(SnackBar(content: Text(unavailableLabel)));
    }
  }

  static Video _songEntry(Video video) => video.musicMetadata != null
      ? video
      : video.copyWith(
          musicMetadata: video.resolveMusicMetadata(
              MusicMetadata(title: video.videoId, artist: '')));

  static Future<void> _playTracks(BuildContext context, List<Video> videos,
      {PlaylistReference? reference,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      PlaylistReference? recommendationSource,
      String? queueTitle,
      MusicCardOrigin? cardOrigin,
      int? startIndex,
      required Duration startAt,
      bool shuffleOnce = false,
      bool songTap = false,
      bool collectionDetail = false,
      ModalRoute<dynamic>? songLauncher,
      bool resultSong = false,
      VoidCallback? onReturnAfterCommit,
      bool Function()? isCurrent,
      List<PlaylistReference?>? recommendationSources,
      bool useCollectionQueue = false}) async {
    if (videos.isEmpty) return;
    if (reference != null && reference.profileId != db.profileId) return;
    if (recommendationSource != null &&
        recommendationSource.profileId != db.profileId) {
      return;
    }
    final sourceRoute = ModalRoute.of(context);
    if (isTv && sourceRoute is! _PlayingMusicSourceRoute) {
      await _openTvPlayer(
          context,
          _MusicTvPlayer(
              videos: videos,
              cardOrigin: cardOrigin,
              reference: reference,
              playlistLoader: playlistLoader,
              continueMix: continueMix,
              recommendationSource: recommendationSource,
              queueTitle: queueTitle,
              startIndex: startIndex ?? 0,
              startAt: startAt,
              shuffleOnce: shuffleOnce,
              songTap: songTap,
              resultSong: resultSong,
              resultSongIsCurrent: isCurrent,
              collectionDetail: collectionDetail));
      return;
    }
    final player = context.read<PlayerCubit>();
    final returnRoute = songLauncher ??
        (sourceRoute is _PlayingMusicSourceRoute ? sourceRoute : null);
    final before = player.state;
    final scope = resultSong
        ? MusicSongTapQueueScope.songOnly
        : returnRoute != null && songTap
            ? player.settings.state.resolveMusicSongTapQueueScope(
                collectionDetail: collectionDetail)
            : null;
    final previousGeneration =
        returnRoute != null && (shuffleOnce || scope?.usesDeviceLibrary == true)
            ? player.playlistGeneration
            : null;
    final failure =
        returnRoute == null ? null : player.musicSelectionFailureRevision.value;
    final playlistGeneration = shuffleOnce ? previousGeneration : null;
    Future<void> startPlayback() {
      if (resultSong) {
        return player.playMusicResultSong(videos.single,
            startAt: startAt,
            cardOrigin: cardOrigin,
            queueTitle: queueTitle,
            isCurrent: isCurrent);
      }
      if (useCollectionQueue) {
        return player.playMusicCollectionQueue(videos,
            queueTitle: queueTitle!,
            startIndex: startIndex ?? 0,
            songTap: songTap,
            collectionDetail: collectionDetail,
            isCurrent: isCurrent,
            recommendationSources: recommendationSources);
      }
      if (reference != null) {
        return player.playPlaylist(videos,
            fromMusic: true,
            reference: reference,
            playlistLoader: playlistLoader,
            continueMix: continueMix,
            startIndex: startIndex ?? 0,
            audio: true,
            startAt: startAt,
            shuffleOnce: shuffleOnce,
            songTap: songTap,
            collectionDetail: collectionDetail);
      }
      if (cardOrigin != null) {
        return player.playMusicFromCard(videos,
            origin: cardOrigin,
            queueTitle: queueTitle,
            startAt: startAt,
            startIndex: startIndex,
            recommendationSource: recommendationSource,
            songTap: songTap,
            collectionDetail: collectionDetail);
      }
      return player.playVideo(videos,
          fromMusic: true,
          recommendationSource: recommendationSource,
          queueTitle: queueTitle,
          audio: true,
          startAt: startAt,
          startIndex: startIndex,
          songTap: songTap,
          collectionDetail: collectionDetail);
    }

    final presentation = player.musicSelectionPresentationRevision;
    final playback = startPlayback();
    if (returnRoute == null) return playback;
    final songOnly = scope == MusicSongTapQueueScope.songOnly;
    final request = player.musicSelectionRequestRevision;
    bool current() =>
        context.mounted &&
        !player.isClosed &&
        player.musicSelectionRequestRevision == request &&
        player.musicSelectionPresentationRevision == presentation &&
        returnRoute.isCurrent &&
        (isCurrent?.call() ?? true);
    bool playable(Video video) =>
        !video.filtered &&
        (!isLocalMusicPlaybackId(video.videoId) ||
            LocalMusicLibrary.instance
                    .playlistTrackById(video.videoId, excludeExplicit: true) !=
                null) &&
        (reference == null || (!video.filterHide && video.isUpcoming != true));
    final assigned = (reference == null
            ? assignPlaybackQueueIds(videos.where(playable))
            : assignPlaylistEntryIds(videos).where(playable))
        .toList();
    final sourceQueue = assigned.map(playbackQueueId).toList();
    final start = startIndex ?? 0;
    final available = (startIndex == null && reference == null) ||
        (start >= 0 && start < videos.length && playable(videos[start]));
    final visibleIndex =
        available ? videos.take(start).where(playable).length : -1;
    final selected = available ? assigned.elementAtOrNull(visibleIndex) : null;
    final selectedId = selected == null ? null : playbackQueueId(selected);
    final scopedTrackId = scope?.usesDeviceLibrary == true && selected != null
        ? LocalMusicLibrary.instance
            .visibleCatalogTrack(selected.videoId)
            ?.playbackId
        : null;
    final scopedId = scopedTrackId != null && selected != null
        ? devicePlaylistQueueOccurrenceId(
            scopedTrackId, selected.videoId, assigned.take(visibleIndex))
        : null;
    bool hasScopedSelection(PlayerState state) =>
        scopedId != null &&
        state.currentQueueId == scopedId &&
        state.offlineCurrentlyPlaying != null;
    bool matchesDeviceScope(PlayerState state) =>
        hasScopedSelection(state) &&
        player.playlistGeneration != previousGeneration;
    final queue = songOnly ? [if (selectedId != null) selectedId] : sourceQueue;
    final shuffledIds = shuffleOnce ? queue.toSet() : null;
    bool matchesQueue(PlayerState state) =>
        matchesDeviceScope(state) ||
        (shuffledIds == null
            ? listEquals(state.videos.map(playbackQueueId).toList(), queue)
            : state.videos.length == queue.length &&
                state.videos.every(
                    (video) => shuffledIds.contains(playbackQueueId(video))));
    // Replaying the active occurrence can have an identical queue throughout
    // preparation. In that case its completed request confirms the handoff.
    String? expectedId(PlayerState snapshot) =>
        shuffleOnce && snapshot.videos.isNotEmpty
            ? playbackQueueId(snapshot.videos.first)
            : selectedId;
    final wasCurrent = hasScopedSelection(before) ||
        (before.currentQueueId == expectedId(before) && matchesQueue(before));
    bool popped = false;
    void returnAfterCommit({bool completed = false}) {
      final state = player.state;
      // With no old song to keep playing, the newly expanded queue owns the
      // screen even while its first decoder is still starting.
      final firstQueue = before.currentQueueId == null &&
          state.currentQueueId == null &&
          !identical(state, before);
      final nextId = expectedId(state);
      if (popped ||
          returnRoute.isFirst ||
          !current() ||
          player.musicSelectionFailureRevision.value != failure ||
          (wasCurrent && !completed) ||
          (playlistGeneration != null &&
              player.playlistGeneration == playlistGeneration) ||
          nextId == null ||
          !state.isAudio ||
          state.isHidden ||
          state.isMini ||
          (!firstQueue &&
              state.currentQueueId != nextId &&
              !matchesDeviceScope(state)) ||
          !matchesQueue(state)) {
        return;
      }
      popped = true;
      onReturnAfterCommit?.call();
      returnRoute.navigator!.pop();
    }

    final subscription = returnRoute.isFirst
        ? null
        : player.stream.listen((_) => returnAfterCommit());
    try {
      returnAfterCommit();
      await playback;
      if (current() && player.musicSelectionFailureRevision.value != failure) {
        if (songLauncher != null) {
          throw StateError('The selected song could not be started.');
        }
        return;
      }
      returnAfterCommit(completed: true);
    } finally {
      unawaited(subscription?.cancel());
    }
  }

  @override
  State<MusicScreen> createState() => MusicScreenState();
}

class MusicScreenState extends State<MusicScreen> with WidgetsBindingObserver {
  final _onlineSearch = TextEditingController();
  final _librarySearch = TextEditingController();
  final _libraryQuery = ValueNotifier('');
  final _onlineSearchFocus = FocusNode();
  final _librarySearchFocus = FocusNode();
  final _playlistFindQuery = TextEditingController();
  final _playlistFindInput = FocusNode();
  final _playlistFindButton = FocusNode();
  final _librarySearchScroll = ScrollController();
  final _searchScrollScope = Object();
  final _songSelection = MusicSongSelection<Object>();
  final _songSelectionCloseFocus = FocusNode();
  int _songSelectionRevision = 0;
  MusicSearchSource _searchSource = MusicSearchSource.online;
  bool _visitedLibrarySearch = false;
  bool _onlineVoiceDraftPending = false;
  String _lastOnlineQuery = '';
  int _onlineDraftRevision = 0;
  int _searchIntentRevision = 0;
  int _searchSessionRevision = 0;
  int _onlineResultRevision = 0;
  int _libraryResultRevision = 0;
  VoidCallback? _shortcutBack;
  late MusicCatalogSearchType _type = widget.initialSearchType;
  bool _musicOnlySearch = false;
  bool _libraryLyricsMode = false;
  _OnlineSearchListing? _onlineListing;
  final _communityFilterChanges = communityFilters.changes;
  final _onlineCooldowns =
      <String?, (InvidiousServiceError, DateTime, Timer)>{};

  String? _cooldownKey(Server? alternate) =>
      (alternate ?? _musicPrimary)?.accountId;

  InvidiousServiceError? _onlineCooldownErrorFor(Server? alternate) =>
      _onlineCooldowns[_cooldownKey(alternate)]?.$1;
  Timer? _suggestionTimer;
  HttpRequestCancellation? _suggestionTransport;
  int _suggestionRequest = 0;
  var _suggestionDraft = (text: '', composing: false);
  ({List<String> items, bool Function() isCurrent})? _onlineSuggestions;
  bool _foreground = true;
  bool _androidKeyboardVisible = false;
  MusicCollection? _collection;
  PlaylistLoadSession? _collectionLoader;
  int _collectionLoadGeneration = -1;
  ({int generation, WidgetBuilder build})? _catalogPagePreview;
  Timer? _catalogPreviewExpiry;
  String? _pendingPlaylistId;
  bool _findingPlaylist = false;
  MusicArtistPage? _artistPage;
  _ArtistReleaseListing? _artistReleases;
  Timer? _artistReleaseCooldown;
  Timer? _artistUploadCooldown;
  final _browseHistory = <({
    MusicCollection? collection,
    PlaylistLoadSession? loader,
    MusicArtistPage? artist,
    _ArtistReleaseListing? releases,
    Future<void> Function()? retry,
  })>[];
  bool _loading = false;
  bool _browseRequest = false;
  bool _returningToOrigin = false;
  bool _retryingSong = false;
  Object? _failure;
  Server? _linkedSongAttempt;
  RecordingFailureStage _linkedSongStage = RecordingFailureStage.metadata;
  Video? _resolvedSong;
  bool _showCommunityHidden = false;
  bool _starting = false;
  int _playRequest = 0;
  Widget? _tvSong;
  int _generation = 0;
  int? _abandonedSongRequest;
  Future<void> Function()? _retry;

  bool get _hasBrowsePage =>
      _collection != null || _artistPage != null || _browseHistory.isNotEmpty;

  bool get _canSwitchSearchSource =>
      widget.embedded &&
      !isTv &&
      !_hasDirectBrowseLink &&
      widget.videoId == null;

  bool get _canPageOnlineSearch =>
      (widget.embedded && !_hasDirectBrowseLink && widget.videoId == null) ||
      (widget.initialMusicOnly && _type == MusicCatalogSearchType.songs);

  bool get _searchingLibrary =>
      _canSwitchSearchSource && _searchSource == MusicSearchSource.library;

  bool get _searchingLyrics => _searchingLibrary && _libraryLyricsMode;

  bool get _canUseOnlineRecents =>
      _canSwitchSearchSource && !_searchingLibrary && !_hasBrowsePage;

  bool get _searched => _onlineListing != null;

  TextEditingController get _search =>
      _searchingLibrary ? _librarySearch : _onlineSearch;

  FocusNode get _queryFocus =>
      _searchingLibrary ? _librarySearchFocus : _onlineSearchFocus;

  void _selectSearchSource(MusicSearchSource source) {
    if (source == _searchSource) return;
    final editing = _queryFocus.hasFocus;
    _clearOnlineSuggestions();
    _searchIntentRevision++;
    setState(() {
      _clearSongSelection();
      _searchSource = source;
      if (source == MusicSearchSource.library) {
        _visitedLibrarySearch = true;
        _onlineListing?.leaveViewport();
      }
    });
    if (editing) _queryFocus.requestFocus();
  }

  Widget _withOnlineRecents(Widget field) {
    return Row(children: [
      Expanded(child: field),
      if (_canUseOnlineRecents)
        MusicOnlineRecentsButton(onUse: (query) {
          if (!_canUseOnlineRecents) return;
          _searchIntentRevision++;
          _onlineVoiceDraftPending = false;
          _fillOnlineQuery(query);
          _queryFocus.requestFocus();
        }),
    ]);
  }

  Future<void> refreshSearch() async {
    if (_hasBrowsePage || _browseRequest || _loading || _tvSong != null) return;
    if (_searchingLibrary) {
      setState(() {});
    } else if (_onlineListing case final listing?) {
      await _submit(
          retryQuery: listing.query, backup: listing.backup, keepFocus: true);
    }
  }

  void _submitActiveSearch() {
    if (_searchingLibrary) {
      _queryFocus.unfocus();
    } else {
      _onlineVoiceDraftPending = false;
      unawaited(_submit(learn: true));
    }
  }

  void _selectOnlineType(MusicCatalogSearchType type) {
    if (_searchingLibrary || _type == type) return;
    final query = _onlineSearch.text.trim();
    // A pasted address or dictated draft needs a submission before changing
    // result types can search its text.
    final shouldSearch = !_onlineVoiceDraftPending &&
        query.isNotEmpty &&
        (query == _onlineListing?.query ||
            ContentLink.completeWebAddress(query) == null);
    _searchIntentRevision++;
    setState(() {
      _clearSongSelection();
      _type = type;
      _onlineListing?.cancelPending();
      if (!shouldSearch && !_browseRequest) {
        _generation++;
        _onlineListing?.discardPreview();
        _onlineListing = null;
        _loading = false;
        _failure = null;
        _retry = null;
      }
    });
    if (shouldSearch) unawaited(_submit());
  }

  void _selectMusicOnly(bool value) {
    if (_musicOnlySearch == value) return;
    final query = _onlineListing?.query;
    final shouldSearch = query != null &&
        query == _onlineSearch.text.trim() &&
        !_onlineVoiceDraftPending;
    _searchIntentRevision++;
    setState(() {
      _musicOnlySearch = value;
      _clearSongSelection();
      _onlineListing?.cancelPending();
      if (!shouldSearch) {
        _generation++;
        _onlineListing?.discardPreview();
        _onlineListing = null;
        _loading = false;
        _failure = null;
        _retry = null;
      }
    });
    if (shouldSearch) unawaited(_submit(retryQuery: query));
  }

  MusicLibrarySearchPreferences? _libraryPreferences(AppState session) =>
      _sameSession(session) && db.profileId == session.profileId
          ? MusicLibrarySearchPreferences.forProfile(db, session.profileId)
          : null;

  void _toggleLibraryLyrics(AppState session) {
    if (!_searchingLibrary || !_sameSession(session)) return;
    setState(() {
      _clearSongSelection();
      _libraryLyricsMode = !_libraryLyricsMode;
      _libraryResultRevision++;
    });
  }

  Future<void> _selectLibraryCategory(
      AppState session, MusicLibrarySearchType? type) async {
    if (!_searchingLibrary) return;
    final preferences = _libraryPreferences(session);
    if (preferences == null) return;
    const all = MusicLibrarySearchType.categories;
    final current = preferences.categories;
    final selected = <MusicLibrarySearchType>{
      if (!_searchingLyrics && current.length < all.length) ...current,
    };
    if (type == null) {
      selected.clear();
    } else if (!selected.add(type)) {
      selected.remove(type);
    }
    final next = selected.isEmpty ? all : selected;
    final changed = !setEquals(current, next);
    if (!_searchingLyrics && !changed) return;
    final write = changed ? preferences.save(next) : null;
    final revision = _libraryResultRevision + 1;
    setState(() {
      _clearSongSelection();
      _libraryLyricsMode = false;
      _libraryResultRevision = revision;
    });
    try {
      await write;
    } catch (_) {
      if (!mounted ||
          !_sameSession(session) ||
          _libraryResultRevision != revision) {
        return;
      }
      setState(() => _libraryResultRevision++);
      if (_searchingLibrary) {
        final locals = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(locals.musicSearchCategoriesSaveFailed)));
      }
    }
  }

  void _searchInputChanged(String input) {
    if (_songSelection.active) setState(_clearSongSelection);
    if (!_searchingLibrary) {
      if (input.trim().isEmpty) _onlineVoiceDraftPending = false;
      return;
    }
    _libraryQuery.value = input;
    if (_librarySearchScroll.hasClients && _librarySearchScroll.offset != 0) {
      _librarySearchScroll.jumpTo(0);
    }
  }

  bool get _canSuggestOnline =>
      _foreground &&
      !_onlineVoiceDraftPending &&
      !_searchingLibrary &&
      !_hasBrowsePage &&
      !(_browseRequest && (_loading || _failure != null)) &&
      isPastedLinkSourceActive(context) &&
      context.read<SettingsCubit?>()?.state.distractionFreeMode != true;

  void _clearOnlineSuggestions() {
    _suggestionTimer?.cancel();
    _suggestionTransport?.cancel();
    _suggestionTransport = null;
    _suggestionRequest++;
    if (_onlineSuggestions != null) {
      setState(() => _onlineSuggestions = null);
    }
  }

  void _onlineDraftChanged() {
    final value = _onlineSearch.value;
    final draft = (
      text: value.text,
      composing: value.isComposingRangeValid && !value.composing.isCollapsed,
    );
    final query = draft.text.trim();
    final listing = _onlineListing;
    final previousQuery = _lastOnlineQuery;
    final queryChanged = query != previousQuery;
    if (queryChanged) _onlineDraftRevision++;
    _lastOnlineQuery = query;
    if (queryChanged &&
        _songArtistLookup &&
        _browseRequest &&
        !_hasBrowsePage &&
        listing == null &&
        _pendingPlaylistId == null) {
      _backToSearch();
    }
    if (queryChanged &&
        listing != null &&
        query != listing.query &&
        (previousQuery == listing.query || query.isEmpty) &&
        !_browseRequest &&
        !_hasBrowsePage) {
      setState(() {
        listing.cancelPending();
        listing.discardPreview();
        _generation++;
        if (query.isEmpty || listing.hits.isEmpty) _onlineListing = null;
        _loading = false;
        _failure = null;
        _retry = null;
      });
    }
    if (queryChanged &&
        listing != null &&
        (query == listing.query ||
            (ContentLink.completeWebAddress(previousQuery) == null) !=
                (ContentLink.completeWebAddress(query) == null))) {
      setState(() {});
    }
    if (draft == _suggestionDraft) return;
    _suggestionDraft = draft;
    _clearOnlineSuggestions();
    if (draft.composing ||
        query.isEmpty ||
        ContentLink.completeWebAddress(query) != null ||
        !_canSuggestOnline) {
      return;
    }
    final request = _suggestionRequest;
    final session = context.read<AppCubit>().state;
    final primary = _musicPrimary;
    final database = db;
    final proxy = NetworkProxy.instance;
    final connection = proxy.config;
    bool connectionCurrent() =>
        _sameSession(session) &&
        identical(database, db) &&
        database.profileId == session.profileId &&
        primary == _musicPrimary &&
        !proxy.isChanging &&
        identical(connection, proxy.config);
    bool current() =>
        request == _suggestionRequest &&
        connectionCurrent() &&
        _canSuggestOnline &&
        _onlineSearch.text.trim() == query;
    bool canRequest() =>
        current() &&
        _queryFocus.hasFocus &&
        _onlineCooldownErrorFor(null) == null;

    _suggestionTimer = Timer(const Duration(milliseconds: 500), () async {
      if (!canRequest()) return;
      final transport = _suggestionTransport = HttpRequestCancellation();
      try {
        final suggestions = await transport.run(() => musicCatalogService
            .searchSuggestions(query, isCurrent: canRequest));
        if (suggestions.isNotEmpty && canRequest()) {
          setState(() => _onlineSuggestions = (
                items: suggestions,
                isCurrent: current,
              ));
        }
      } catch (error) {
        // Only a server-wide Retry-After affects subsequent searches.
        _recordOnlineCooldown(error, session,
            connectionCurrent: connectionCurrent());
      } finally {
        if (identical(_suggestionTransport, transport)) {
          _suggestionTransport = null;
        }
      }
    });
  }

  void _useOnlineSuggestion(String suggestion, {required bool submit}) {
    final suggestions = _onlineSuggestions;
    if (suggestions == null ||
        !suggestions.isCurrent() ||
        !suggestions.items.contains(suggestion)) {
      return;
    }
    _fillOnlineQuery(suggestion, refreshSuggestions: !submit);
    if (submit) {
      _submitActiveSearch();
    } else {
      _queryFocus.requestFocus();
    }
  }

  bool get _editingListedQuery =>
      !_browseRequest &&
      !_hasBrowsePage &&
      _onlineListing != null &&
      _onlineListing!.query != _onlineSearch.text.trim();

  void _dismissOnlineSuggestions() {
    _clearOnlineSuggestions();
    if (_canRestoreListedQuery) {
      _fillOnlineQuery(_onlineListing!.query);
    }
    _queryFocus.unfocus();
  }

  bool get _canRestoreListedQuery =>
      !_searchingLibrary &&
      _editingListedQuery &&
      !_onlineVoiceDraftPending &&
      ContentLink.completeWebAddress(_onlineSearch.text.trim()) == null;

  // Stored queries stay local until the next edit or an explicit submission.
  void _fillOnlineQuery(String query, {bool refreshSuggestions = false}) {
    if (_songSelection.active) _closeSongSelection();
    if (!refreshSuggestions) {
      _clearOnlineSuggestions();
      _suggestionDraft = (text: query, composing: false);
    }
    _onlineSearch.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
  }

  void _fillOnlineVoiceDraft(String transcript) {
    _onlineVoiceDraftPending = true;
    _fillOnlineQuery(transcript);
  }

  void focusSearch({MusicSearchSource? source, VoidCallback? onBack}) {
    if (onBack != null) setState(() => _shortcutBack = onBack);
    if (_hasBrowsePage || _browseRequest) {
      _backToSearch(clearHistory: true);
    }
    if (source != null && _canSwitchSearchSource) _selectSearchSource(source);
    if (_queryFocus.hasFocus) {
      // Android's Back button can hide the IME while the field keeps focus.
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    } else {
      _queryFocus.requestFocus();
    }
  }

  void leaveSearch() {
    _clearOnlineSuggestions();
    _searchIntentRevision++;
    if (_songSelection.active ||
        _shortcutBack != null ||
        _onlineListing?.pending != null) {
      setState(() {
        _clearSongSelection();
        _shortcutBack = null;
        _onlineListing?.leaveViewport();
      });
    }
  }

  // A direct catalog link has no search results to return to. Preserve in-page
  // history first; submitting a search establishes a new local destination.
  bool get _songArtistLookup =>
      widget.artistFromSong &&
      widget.artistId == null &&
      widget.initialQuery != null &&
      widget.initialSearchType == MusicCatalogSearchType.artists;

  bool get _atSongArtistDestination {
    if (_searchingLibrary ||
        _browseHistory.isNotEmpty ||
        _collection != null ||
        _pendingPlaylistId != null) {
      return false;
    }
    if (_artistPage != null) return _returnToOrigin;
    if (_type != widget.initialSearchType ||
        _onlineSearch.text.trim() != (widget.initialQuery ?? '')) {
      return false;
    }
    return _searched || _browseRequest && (_loading || _failure != null);
  }

  bool get _hasDirectBrowseLink =>
      widget.artistId != null || widget.playlistId != null || _songArtistLookup;

  bool get _returnToOrigin =>
      _hasBrowsePage &&
      !_searched &&
      _browseHistory.isEmpty &&
      _hasDirectBrowseLink;

  Server? _musicPrimary;

  Server? _effectiveMusicPrimary(AppState session) =>
      ActivityInstanceRoute.primaryFor(
          db, InstanceActivity.music, session.server);

  void _musicPreferenceChanged() {
    if (!mounted) return;
    final session = context.read<AppCubit>().state;
    final next = _effectiveMusicPrimary(session);
    final previous = _musicPrimary;
    if (next == previous) {
      final listing = _onlineListing;
      if (listing != null && listing.retryBackupPreference != null) {
        unawaited(_refreshSearchBackups(listing, session));
      }
      return;
    }
    _musicPrimary = next;
    // The player already owns its admitted source. Retire browsing state
    // without replacing an active TV player or re-running the current query.
    if (widget.videoId != null && widget.playlistId == null) return;
    _generation++;
    _searchIntentRevision++;
    _searchSessionRevision++;
    _clearOnlineSuggestions();
    setState(() {
      _clearOnlineCooldown();
      _artistReleaseCooldown?.cancel();
      _artistReleaseCooldown = null;
      _artistUploadCooldown?.cancel();
      _artistUploadCooldown = null;
      _clearCatalogPagePreview();
      _clearSongSelection();
      _resetPlaylistFind();
      _onlineListing?.cancelPending();
      _onlineListing?.discardPreview();
      _onlineListing = null;
      _collection = null;
      _collectionLoader = null;
      _pendingPlaylistId = null;
      _artistPage = null;
      _artistReleases = null;
      _browseHistory.clear();
      _retry = null;
      _failure = null;
      _loading = false;
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(warmMusicLibrary());
    _musicPrimary = _effectiveMusicPrimary(context.read<AppCubit>().state);
    InstanceActivityPreferences.revision.addListener(_musicPreferenceChanged);
    _musicOnlySearch = widget.initialMusicOnly;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _onlineSearch.addListener(_onlineDraftChanged);
    _communityFilterChanges.addListener(_onlineFilterChanged);
    musicHistoryPrivacyRevision.addListener(_retireCachedSearchPreview);
    NetworkProxy.instance.addBeforeApply(_retireOnlineConnection);
    _loading = widget.videoId != null &&
        widget.playlistId == null &&
        _sameSession(context.read<AppCubit>().state);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openInitial();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final keyboardVisible = defaultTargetPlatform == TargetPlatform.android &&
        (MediaQuery.maybeViewInsetsOf(context)?.bottom ?? 0) > 0;
    final keyboardClosed = _androidKeyboardVisible && !keyboardVisible;
    _androidKeyboardVisible = keyboardVisible;
    if (keyboardClosed && !_searchingLibrary) {
      _dismissOnlineSuggestions();
    } else if (!isPastedLinkSourceActive(context)) {
      _clearOnlineSuggestions();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _clearOnlineSuggestions();
  }

  @override
  void didUpdateWidget(MusicScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId != widget.videoId ||
        oldWidget.startIndex != widget.startIndex ||
        oldWidget.cardOrigin != widget.cardOrigin ||
        !listEquals(oldWidget.queue, widget.queue) ||
        oldWidget.playlistId != widget.playlistId ||
        oldWidget.publicPlaylist != widget.publicPlaylist ||
        oldWidget.artistId != widget.artistId ||
        oldWidget.artistFromSong != widget.artistFromSong ||
        oldWidget.startAt != widget.startAt ||
        oldWidget.initialMusicOnly != widget.initialMusicOnly ||
        oldWidget.initialSearchType != widget.initialSearchType ||
        oldWidget.initialQuery != widget.initialQuery) {
      _clearCatalogPagePreview();
      _clearOnlineSuggestions();
      _generation++;
      _searchIntentRevision++;
      _searchSessionRevision++;
      _clearSongSelection();
      _resetPlaylistFind();
      _artistReleases?.retirePendingPages();
      _onlineListing?.cancelPending();
      _onlineListing?.discardPreview();
      _onlineListing = null;
      _collection = null;
      _collectionLoader = null;
      _artistPage = null;
      _artistReleases = null;
      _browseHistory.clear();
      _tvSong = null;
      _resolvedSong = null;
      _loading = false;
      _pendingPlaylistId = null;
      _browseRequest = false;
      _retryingSong = false;
      _showCommunityHidden = false;
      _failure = null;
      _retry = null;
      _searchSource = MusicSearchSource.online;
      _onlineVoiceDraftPending = false;
      _type = widget.initialSearchType;
      _musicOnlySearch = widget.initialMusicOnly;
      _onlineSearch.clear();
      _openInitial();
    }
  }

  @override
  void dispose() {
    _generation++;
    _onlineListing?.cancelPending();
    _onlineListing?.discardPreview();
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.removeBeforeApply(_retireOnlineConnection);
    InstanceActivityPreferences.revision
        .removeListener(_musicPreferenceChanged);
    _clearOnlineCooldown();
    _communityFilterChanges.removeListener(_onlineFilterChanged);
    musicHistoryPrivacyRevision.removeListener(_retireCachedSearchPreview);
    _clearCatalogPagePreview();
    _artistReleaseCooldown?.cancel();
    _suggestionTimer?.cancel();
    _suggestionTransport?.cancel();
    _artistUploadCooldown?.cancel();
    _onlineSearch.removeListener(_onlineDraftChanged);
    _onlineSearch.dispose();
    _librarySearch.dispose();
    _libraryQuery.dispose();
    _librarySearchScroll.dispose();
    _onlineSearchFocus.dispose();
    _librarySearchFocus.dispose();
    _playlistFindQuery.dispose();
    _playlistFindInput.dispose();
    _playlistFindButton.dispose();
    _songSelectionCloseFocus.dispose();
    super.dispose();
  }

  bool _sameSession(AppState initial) {
    if (!mounted) return false;
    final current = context.read<AppCubit>().state;
    return !current.globalLoading &&
        !current.sessionRecoveryRequired &&
        current.profileId == initial.profileId &&
        current.sessionRevision == initial.sessionRevision &&
        current.server == initial.server;
  }

  bool _active(int generation, AppState initial) =>
      mounted && generation == _generation && _sameSession(initial);

  void _clearForSession() {
    _clearCatalogPagePreview();
    _musicPrimary = _effectiveMusicPrimary(context.read<AppCubit>().state);
    _clearOnlineCooldown();
    _clearOnlineSuggestions();
    _onlineListing?.cancelPending();
    _onlineListing?.discardPreview();
    _generation++;
    _searchIntentRevision++;
    _searchSessionRevision++;
    if (_onlineVoiceDraftPending ||
        _canSwitchSearchSource ||
        (widget.initialSearchType == MusicCatalogSearchType.artists &&
            widget.initialQuery != null)) {
      _onlineSearch.clear();
    }
    _onlineVoiceDraftPending = false;
    if (_canSwitchSearchSource) {
      _librarySearch.clear();
      _libraryQuery.value = '';
      _type = MusicCatalogSearchType.songs;
      _musicOnlySearch = widget.initialMusicOnly;
      _libraryLyricsMode = false;
    }
    _artistReleaseCooldown?.cancel();
    _artistReleaseCooldown = null;
    _artistUploadCooldown?.cancel();
    _artistUploadCooldown = null;
    setState(() {
      _clearSongSelection();
      _resetPlaylistFind();
      _loading = false;
      _retryingSong = false;
      _failure = null;
      _onlineListing = null;
      _resolvedSong = null;
      _showCommunityHidden = false;
      _starting = false;
      _tvSong = null;
      _collection = null;
      _collectionLoader = null;
      _pendingPlaylistId = null;
      _artistPage = null;
      _artistReleases = null;
      _browseHistory.clear();
      _retry = null;
    });
  }

  Future<void> _openInitial() async {
    if (widget.playlistId != null) {
      await _openCollection(widget.playlistId!,
          knownPublic: widget.publicPlaylist);
    } else if (widget.videoId != null) {
      final launch = widget.songLaunch;
      if (launch == null) {
        await _openSong(widget.videoId!, startAt: widget.startAt);
      } else if (!launch._resolver.isCompleted) {
        launch._resolver.complete((current) async {
          if (!mounted || !current()) return;
          await _openSong(widget.videoId!,
              startAt: widget.startAt, selectionCurrent: current);
          if (!mounted || !current() || _failure == null) return;
          if (isTv) return; // The TV route owns its Retry and its player.
          final route = ModalRoute.of(context);
          if (route != null && route.isCurrent && !route.isFirst) {
            // Return to the tapped row. Its scoped Retry reopens this route.
            launch._returningToSource = true;
            route.navigator!.pop();
          }
          throw _failure!;
        });
      }
    } else if (widget.artistId != null) {
      await _openArtist(widget.artistId!,
          name: widget.artistName, fromSong: widget.artistFromSong);
    } else if (widget.initialQuery?.trim().isNotEmpty == true) {
      _searchIntentRevision++;
      _searchSource = MusicSearchSource.online;
      _onlineVoiceDraftPending = false;
      _fillOnlineQuery(widget.initialQuery!.trim());
      _type = widget.initialSearchType;
      await _submit(resolveArtist: _songArtistLookup);
    }
  }

  Future<void> _run(Future<void> Function(int, AppState) operation,
      Future<void> Function() retry,
      {bool browse = false, String? playlistId}) async {
    final session = context.read<AppCubit>().state;
    if (!_sameSession(session)) return;
    if (browse) _clearOnlineSuggestions();
    final generation = ++_generation;
    final connection = NetworkProxy.instance.revision;
    setState(() {
      _clearSongSelection();
      if (browse) {
        _onlineListing?.cancelPending();
        _resetPlaylistFind();
      }
      // Back must restore the source even while the destination is loading
      // or showing its retry action.
      if (browse && (_collection != null || _artistPage != null)) {
        _artistReleases?.retirePendingPages();
        _browseHistory.add((
          collection: _collection,
          loader: _collectionLoader,
          artist: _artistPage,
          releases: _artistReleases,
          retry: _retry,
        ));
        _collection = null;
        _collectionLoader = null;
        _artistPage = null;
        _artistReleases = null;
      }
      _clearCatalogPagePreview();
      _loading = true;
      _pendingPlaylistId = playlistId;
      _browseRequest = browse;
      _retryingSong = false;
      _failure = null;
      _retry = retry;
    });
    try {
      await operation(generation, session);
    } catch (error) {
      if (_active(generation, session)) {
        if (browse && error is InvidiousServiceError && error.isRateLimited) {
          _recordOnlineCooldown(error, session,
              connectionCurrent: !NetworkProxy.instance.isChanging &&
                  NetworkProxy.instance.revision == connection);
        }
        setState(() {
          if (error is MusicPlaylistAccessChanged ||
              playlistId != null && _invalidatesCatalogResults(error)) {
            _collection = null;
            _collectionLoader = null;
            _clearSongSelection();
          }
          _failure = error;
        });
      }
    } finally {
      if (_active(generation, session)) {
        setState(() {
          _clearCatalogPagePreview();
          _loading = false;
          _pendingPlaylistId = null;
          _retryingSong = false;
        });
      }
    }
  }

  Map<String, MusicArtist> _matchingSongArtists(
      String query, Iterable<MusicCatalogSearchHit> hits) {
    if (!_songArtistLookup || query != widget.initialQuery?.trim()) {
      return const {};
    }
    final label = musicRecordingLabel(query);
    return {
      for (final hit in hits.whereType<MusicCatalogArtistHit>())
        if (musicRecordingLabel(
                _topicSearchQuery(hit.artist.name) ?? hit.artist.name) ==
            label)
          hit.artist.id: hit.artist,
    };
  }

  Future<void> _submit({
    bool learn = false,
    bool resolveArtist = false,
    String? retryQuery,
    Server? backup,
    bool keepFocus = false,
  }) async {
    final query = retryQuery ?? _onlineSearch.text.trim();
    if (_searchingLibrary ||
        query.isEmpty ||
        _onlineSearch.text.trim() != query) {
      return;
    }
    final draft = _onlineSuggestions;
    var suggestions =
        learn && draft != null && draft.isCurrent() ? draft.items : null;
    if (!keepFocus) _clearOnlineSuggestions();
    final app = context.read<AppCubit>();
    final session = app.state;
    if (!_sameSession(session)) return;
    final route = ModalRoute.of(context);
    final privacyRevision = musicHistoryPrivacyRevision.value;
    final intent = _searchIntentRevision;
    if (!keepFocus) FocusManager.instance.primaryFocus?.unfocus();
    if (learn && ContentLink.completeWebAddress(query) != null) {
      if (!isPastedLinkSourceActive(context)) return;
      final draftRevision = _onlineDraftRevision;
      final generation = _generation;
      bool current() =>
          _active(generation, session) &&
          draftRevision == _onlineDraftRevision &&
          intent == _searchIntentRevision &&
          _onlineSearch.text.trim() == query &&
          isPastedLinkSourceActive(context);
      final action = await app.submitPastedAppLink(query,
          music: true,
          chooseOpen: () => choosePastedLinkAction(context),
          isCurrent: current);
      if (!current() || action == PastedLinkAction.handled) return;
      if (action == PastedLinkAction.searchAsText) learn = false;
    }
    final listing = _OnlineSearchListing(query, _type,
        backup: backup,
        paginated: _canPageOnlineSearch,
        verifiedSongsOnly: _canPageOnlineSearch &&
            _type == MusicCatalogSearchType.songs &&
            _musicOnlySearch);
    final previous = _onlineListing;
    if (retryQuery != null &&
        backup == null &&
        previous != null &&
        previous.backup == null &&
        previous.query == query &&
        previous.type == _type &&
        previous.connectionCurrent &&
        previous.submittedByUser) {
      listing.submittedByUser = true;
      if (previous.correction case final phrase?) suggestions = [phrase];
    }
    final sameFirstPage = previous != null &&
        previous.query == query &&
        previous.type == _type &&
        previous.backup == backup &&
        previous.paginated == listing.paginated &&
        previous.verifiedSongsOnly == listing.verifiedSongsOnly &&
        previous.nextPage == 1 &&
        previous.connectionCurrent;
    final pending =
        retryQuery == null && sameFirstPage && previous.pending != null
            ? previous
            : null;
    // A button and IME submission can arrive together. Keep the request and
    // its previews, and count the first explicit submission just once.
    if (learn && pending?.submittedByUser != true) {
      (pending ?? listing).submittedByUser = true;
      if (_canUseOnlineRecents && MusicOnlineRecents.canSaveQuery(query)) {
        unawaited(_rememberOnlineSearch(query, session));
      }
      unawaited(_learnSearch(query, session, intent));
    }
    if (pending != null) return;
    void previewExpired() {
      if (mounted && identical(_onlineListing, listing)) setState(() {});
    }

    if (retryQuery != null && sameFirstPage && previous.hasPreview) {
      listing.publishPreview(previous.preview,
          cacheLifetime: previous.cacheRemaining, onExpiry: previewExpired);
    }
    setState(() {
      previous?.cancelPending();
      previous?.discardPreview();
      _onlineListing = listing;
      _onlineResultRevision++;
      _showCommunityHidden = false;
      _resetPlaylistFind();
      _collection = null;
      _collectionLoader = null;
      _artistPage = null;
      _artistReleases = null;
      _browseHistory.clear();
    });
    await _run((generation, session) async {
      final primary = _effectiveMusicPrimary(session);
      final request = listing.pending = HttpRequestCancellation();
      bool ownsResults() =>
          _active(generation, session) &&
          route?.isActive != false &&
          identical(_onlineListing, listing) &&
          identical(listing.pending, request) &&
          _onlineSearch.text.trim() == query &&
          _type == listing.type;
      bool current() => ownsResults() && listing.connectionCurrent;
      void preview(List<MusicCatalogSearchHit> hits,
          {Duration? cacheLifetime}) {
        if (cacheLifetime != null &&
            privacyRevision != musicHistoryPrivacyRevision.value) {
          return;
        }
        if (!_searchingLibrary && current() && hits.isNotEmpty) {
          setState(() => listing.publishPreview(hits,
              cacheLifetime: cacheLifetime, onExpiry: previewExpired));
        }
      }

      try {
        final cooldown = _onlineCooldownErrorFor(backup);
        if (cooldown != null) {
          throw cooldown;
        }
        // Older standalone song lists preserve distinct occurrences. Use the
        // cancellable page endpoint for the other typed catalog lookups.
        var page = await request.run(() async => backup == null &&
                !listing.paginated &&
                listing.type == MusicCatalogSearchType.songs
            ? MusicCatalogSearchPage(
                hits: (await musicCatalogService.searchSongs(query))
                    .map(MusicCatalogSongHit.new)
                    .toList(),
                rawKeys: const [],
              )
            : await _searchOnlinePage(listing, 1, current,
                onProgress: (page) => preview(page.hits),
                onCached: backup == null
                    ? (page, validFor) =>
                        preview(page.hits, cacheLifetime: validFor)
                    : null,
                onArtistPreview: preview));
        if (listing.submittedByUser &&
            listing.paginated &&
            backup == null &&
            listing.type == MusicCatalogSearchType.songs &&
            page.rawCount == 0 &&
            page.hits.isEmpty &&
            current()) {
          page = await _closeSongMatches(
                  listing, request, current, suggestions, session) ??
              page;
        }
        if (!ownsResults()) return;
        if (!listing.connectionCurrent) {
          throw const MusicCatalogException(
              'The music connection changed. Retry the request.');
        }
        setState(() => listing.accept(page, showHidden: _showCommunityHidden));
      } on HttpRequestCancelled {
        // A different query, route, or profile owns the screen now.
      } catch (error) {
        _recordOnlineCooldown(error, session,
            alternate: backup,
            connectionCurrent: listing.connectionCurrent &&
                (backup != null || primary == _effectiveMusicPrimary(session)));
        if (!ownsResults()) return;
        if (!listing.connectionCurrent || _invalidatesCatalogResults(error)) {
          setState(listing.discardPreview);
        }
        unawaited(_refreshSearchBackups(listing, session));
        rethrow;
      } finally {
        if (identical(listing.pending, request)) listing.pending = null;
      }
    }, () async {
      if (identical(_onlineListing, listing) && _sameSession(session)) {
        await _submit(
            retryQuery: query,
            backup: listing.retryBackup,
            resolveArtist: resolveArtist);
      }
    });
    if (resolveArtist &&
        mounted &&
        intent == _searchIntentRevision &&
        identical(_onlineListing, listing) &&
        _sameSession(session) &&
        route?.isCurrent != false &&
        listing.connectionCurrent &&
        _failure == null &&
        !_browseRequest &&
        !_queryFocus.hasFocus &&
        _type == MusicCatalogSearchType.artists &&
        _onlineSearch.text.trim() == query) {
      final match =
          _matchingSongArtists(query, listing.hits).values.singleOrNull;
      if (match != null) {
        _onlineListing = null;
        await _openArtist(match.id, name: match.name, fromSong: true);
        return;
      }
    }
    if (intent == _searchIntentRevision &&
        listing.type == MusicCatalogSearchType.albums &&
        listing.nextPage == 2 &&
        listing.hits.isEmpty) {
      await _loadMore(listing, automatic: true);
    }
  }

  Future<void> _refreshSearchBackups(
      _OnlineSearchListing listing, AppState session) async {
    final database = db;
    if (!_sameSession(session) ||
        database.profileId != session.profileId ||
        !listing.connectionCurrent) {
      return;
    }
    final preference = InstanceActivityPreferences.preference(
        database, InstanceActivity.music);
    if (listEquals(
        listing.retryBackupPreference?.backups, preference.backups)) {
      return;
    }
    listing.retryBackupPreference = preference;
    if (listing.eligibleBackups != null) {
      setState(() => listing.eligibleBackups = null);
    }
    try {
      final backups = await musicCatalogService.publicSearchBackups();
      if (_sameSession(session) &&
          identical(db, database) &&
          identical(_onlineListing, listing) &&
          identical(listing.retryBackupPreference, preference) &&
          listing.connectionCurrent) {
        setState(() => listing.eligibleBackups = backups);
      }
    } catch (_) {
      // Backup eligibility is optional. Keep the original search error visible.
    }
  }

  Future<MusicCatalogSearchPage?> _closeSongMatches(
      _OnlineSearchListing listing,
      HttpRequestCancellation parent,
      bool Function() isCurrent,
      List<String>? suggestions,
      AppState session) async {
    final spelling = listing.spelling;
    final primary = _effectiveMusicPrimary(session);
    bool connectionCurrent() =>
        listing.connectionCurrent &&
        _sameSession(session) &&
        primary == _effectiveMusicPrimary(session);
    bool available() =>
        isCurrent() &&
        connectionCurrent() &&
        _canSuggestOnline &&
        _onlineCooldownErrorFor(null) == null;
    if (!spelling.enabled || !available()) return null;
    final request = HttpRequestCancellation();
    final detach = parent.onCancel(request.cancel);
    bool current() => !request.isCancelled && available();
    String? correction;
    List<MusicCatalogSongHit> matches = const [];
    void collect(MusicCatalogSearchPage page) {
      if (!current()) return;
      matches = page.hits
          .whereType<MusicCatalogSongHit>()
          .where((hit) =>
              spelling.songDistance(hit.track.title, hit.track.artists) != null)
          .toList();
    }

    try {
      await request.run<void>(() async {
        final words = suggestions ??
            await musicCatalogService.searchSuggestions(listing.query,
                isCurrent: current);
        if (!current()) return;
        final phrase = spelling.correction(words);
        if (phrase == null || ContentLink.completeWebAddress(phrase) != null) {
          return;
        }
        correction = phrase;
        collect(await musicCatalogService.searchSuggestedSongs(phrase,
            isCurrent: current, onProgress: collect));
      }).timeout(const Duration(seconds: 4), onTimeout: request.cancel);
    } on HttpRequestCancelled {
      return null;
    } catch (error) {
      _recordOnlineCooldown(error, session,
          connectionCurrent: connectionCurrent());
      if (!current() || _invalidatesCatalogResults(error)) return null;
    } finally {
      detach();
      request.cancel();
    }
    if (!available() || matches.isEmpty) return null;
    listing.correction = correction;
    return MusicCatalogSearchPage(
        hits: matches, rawKeys: const [], rawCount: 0);
  }

  Future<MusicCatalogSearchPage> _searchOnlinePage(
          _OnlineSearchListing listing, int page, bool Function() isCurrent,
          {required void Function(MusicCatalogSearchPage) onProgress,
          void Function(MusicCatalogSearchPage, Duration)? onCached,
          void Function(List<MusicCatalogArtistHit>)? onArtistPreview}) =>
      musicCatalogService.searchPageProgressively(
          listing.query, listing.type, page,
          isCurrent: isCurrent,
          backup: listing.backup,
          verifySongs: listing.verifiedSongsOnly,
          onProgress: onProgress,
          onCached: onCached,
          onArtistPreview: onArtistPreview);

  bool _invalidatesCatalogResults(Object error) =>
      error is MusicPlaylistAccessChanged ||
      (isMusicGatewayAccessFailure(error) &&
          !isMusicBrowseConnectionFailure(error)) ||
      (error is InvidiousServiceError &&
          (error.isGatewayAccessFailure ||
              const {401, 403, 404, 410, 451}.contains(error.statusCode) ||
              error.errorCode == 'Invalid scope' ||
              error.message == 'Invalid scope'));

  Future<void> _retireOnlineConnection() async {
    if (!mounted) return;
    if (_catalogPagePreview != null) setState(_clearCatalogPagePreview);
    final artistListings = [
      if (_artistReleases case final listing?) listing,
      for (final page in _browseHistory)
        if (page.releases case final listing?) listing,
    ];
    if (artistListings.isNotEmpty) {
      setState(() {
        for (final listing in artistListings) {
          listing.retired = true;
          listing.loading = false;
          listing.uploadsLoading = false;
        }
      });
    }
    _clearOnlineCooldown();
    if (!_searchingLibrary && _songSelection.active) _closeSongSelection();
    _clearOnlineSuggestions();
    _retireOnlineSearch();
    final id = _pendingPlaylistId ?? _collection?.id;
    if (id != null || _browseHistory.any((page) => page.collection != null)) {
      setState(() {
        _browseHistory.removeWhere((page) => page.collection != null);
        if (id != null) {
          _generation++;
          _clearSongSelection();
          _resetPlaylistFind();
          _collection = null;
          _collectionLoader = null;
          _pendingPlaylistId = null;
          _loading = false;
          _failure = const MusicPlaylistAccessChanged();
        }
      });
    }
  }

  void _retireOnlineSearch() {
    final listing = _onlineListing;
    if (!mounted || listing == null || listing.retired) return;
    setState(() {
      listing.discardPreview();
      listing.cancelPending();
      if (_browseRequest || _hasBrowsePage) {
        // Back from an open detail still leads to Search, including on a
        // direct-link route where the user subsequently submitted a query.
        listing.retired = true;
        listing.hits.clear();
        return;
      }
      _onlineListing = null;
      _generation++;
      if (!_searchingLibrary) _clearSongSelection();
      _loading = false;
      _failure = null;
      _retry = null;
    });
  }

  void _clearOnlineCooldown() {
    for (final cooldown in _onlineCooldowns.values) {
      cooldown.$3.cancel();
    }
    _onlineCooldowns.clear();
  }

  void _recordOnlineCooldown(Object error, AppState session,
      {Server? alternate, required bool connectionCurrent}) {
    // A retired query can still receive a server-wide Retry-After.
    if (error is! InvidiousServiceError ||
        !_sameSession(session) ||
        !connectionCurrent) {
      return;
    }
    final server = alternate ?? _effectiveMusicPrimary(session);
    final key = _cooldownKey(alternate);
    final previous = _onlineCooldowns[key];
    if (identical(error, previous?.$1)) return;
    final delay = error.localRetryAfterFor(server?.url);
    if (delay == null || delay <= Duration.zero) return;
    final until = DateTime.now().add(delay);
    if (previous?.$2.isAfter(until) == true) return;
    setState(() {
      previous?.$3.cancel();
      _onlineCooldowns[key] = (
        error,
        until,
        Timer(delay, () {
          if (mounted) setState(() => _onlineCooldowns.remove(key));
        })
      );
    });
  }

  Future<void> _loadMore(_OnlineSearchListing listing,
      {bool automatic = false}) async {
    if (!mounted) return;
    final session = context.read<AppCubit>().state;
    final route = ModalRoute.of(context);
    final generation = _generation;
    final intent = _searchIntentRevision;
    bool ownsResults() =>
        _active(generation, session) &&
        intent == _searchIntentRevision &&
        identical(_onlineListing, listing) &&
        listing.query == _onlineSearch.text.trim() &&
        _type == listing.type &&
        _canPageOnlineSearch &&
        !_searchingLibrary &&
        !_loading &&
        !_hasBrowsePage &&
        TickerMode.of(context) &&
        route?.isCurrent != false;
    if (!ownsResults() ||
        !listing.hasMore ||
        listing.pending != null ||
        _onlineCooldownErrorFor(listing.backup) != null ||
        (automatic && !listing.canAutoPage)) {
      return;
    }
    if (!listing.connectionCurrent) {
      _retireOnlineSearch();
      return;
    }
    final primary = _effectiveMusicPrimary(session);
    final request = HttpRequestCancellation();
    bool current() =>
        ownsResults() &&
        identical(listing.pending, request) &&
        listing.connectionCurrent;
    setState(() {
      listing.pending = request;
    });
    try {
      do {
        final page = await request.run(() => _searchOnlinePage(
                listing, listing.nextPage, current, onProgress: (page) {
              if (current() && page.hits.isNotEmpty) {
                setState(() => listing.publishPreview(page.hits));
              }
            }));
        if (!current()) return;
        setState(() => listing.accept(page, showHidden: _showCommunityHidden));
        // Keep moving across filtered rows while the user is at the end.
        // After a bounded run, the footer allows an explicit next page.
      } while (automatic &&
          _onlineCooldownErrorFor(listing.backup) == null &&
          listing.hasMore &&
          listing.emptyVisiblePages > 0 &&
          listing.emptyVisiblePages < listing.maxEmptyVisiblePages);
    } on HttpRequestCancelled {
      // A retired page cannot change the visible results or retry controls.
    } catch (error) {
      _recordOnlineCooldown(error, session,
          alternate: listing.backup,
          connectionCurrent: listing.connectionCurrent &&
              (listing.backup != null ||
                  primary == _effectiveMusicPrimary(session)));
      if (current()) {
        if (_invalidatesCatalogResults(error)) {
          setState(() {
            listing.discardPreview();
            listing.hits.clear();
            listing.hasMore = false;
            _clearSongSelection();
            _failure = error;
            _retry = () =>
                _submit(retryQuery: listing.query, backup: listing.retryBackup);
          });
          unawaited(_refreshSearchBackups(listing, session));
        } else {
          setState(() => listing.failure = error);
        }
      }
    } finally {
      if (mounted &&
          identical(_onlineListing, listing) &&
          identical(listing.pending, request)) {
        setState(() {
          listing.pending = null;
          if (!listing.connectionCurrent) listing.hasMore = false;
        });
      }
    }
  }

  Future<void> _learnSearch(String query, AppState session, int intent) async {
    final recommendations =
        RecommendationService.forProfile(db, session.profileId);
    try {
      await recommendations.recordSearch(query, RecommendationDomain.music);
    } catch (_) {
      if (mounted && intent == _searchIntentRevision && _sameSession(session)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.recommendationError)));
      }
    }
  }

  Future<void> _rememberOnlineSearch(String query, AppState session) async {
    final database = db;
    bool current() =>
        identical(db, database) &&
        _sameSession(session) &&
        database.profileId == session.profileId;
    if (!current()) return;
    try {
      final recents =
          MusicOnlineRecents.forProfile(database, session.profileId);
      if (recents.enabled) {
        await recents.recordSubmission(query, isCurrent: current);
      }
    } catch (_) {
      if (mounted && current() && isPastedLinkSourceActive(context)) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(AppLocalizations.of(context)!.error)));
      }
    }
  }

  bool _isSavedPublicPlaylist(String id) {
    final playlistId = id.startsWith('VL') ? id.substring(2) : id;
    return isMusicPlaylistOverlapCandidate(playlistId) &&
        MusicLibraryService.forProfile(db, db.profileId)
            .contains(MusicLibraryKind.playlist, playlistId);
  }

  void _clearCatalogPagePreview() {
    _catalogPreviewExpiry?.cancel();
    _catalogPreviewExpiry = null;
    _catalogPagePreview = null;
  }

  void _showCatalogPagePreview(
      Object page, Duration validFor, int generation, AppState session) {
    if (!_active(generation, session) ||
        _collection != null ||
        db.musicHistoryRecordingPaused ||
        validFor <= Duration.zero) {
      return;
    }
    final database = db;
    final proxy = NetworkProxy.instance.revision;
    final privacy = musicHistoryPrivacyRevision.value;
    final filters = MusicDiscoverCache.filterFingerprint(database);
    final country = database.getSettings(browsingCountry)?.value;
    final primary = _effectiveMusicPrimary(session);
    if (primary == null) return;
    final library = MusicLibraryService.forProfile(database, session.profileId);
    final visibility = MusicVisibility.forProfile(database, session.profileId);
    final gates = Listenable.merge([
      _communityFilterChanges,
      NetworkProxy.instance.changes,
      musicHistoryPrivacyRevision,
      library.changes,
      visibility,
    ]);
    setState(() {
      _clearCatalogPagePreview();
      _catalogPagePreview = (
        generation: generation,
        build: (_) => ListenableBuilder(
              listenable: gates,
              builder: (context, _) {
                final blocked = page is MusicCollection &&
                    library.restrictedPlaylistSource(page.id) != null;
                if (!_active(generation, session) ||
                    blocked ||
                    !identical(database, db) ||
                    NetworkProxy.instance.isChanging ||
                    NetworkProxy.instance.revision != proxy ||
                    musicHistoryPrivacyRevision.value != privacy ||
                    MusicDiscoverCache.filterFingerprint(database) != filters ||
                    database.getSettings(browsingCountry)?.value != country ||
                    _effectiveMusicPrimary(session) != primary) {
                  return const Center(child: CircularProgressIndicator());
                }
                return ServerScope(
                  server: primary,
                  requireExactEndpoint: true,
                  child: _catalogPreviewContent(
                      context, page, visibility, session),
                );
              },
            ),
      );
      _catalogPreviewExpiry = Timer(validFor, () {
        if (mounted && _catalogPagePreview?.generation == generation) {
          setState(_clearCatalogPagePreview);
        }
      });
    });
  }

  Widget _catalogPreviewContent(BuildContext context, Object page,
      MusicVisibility visibility, AppState session) {
    final locals = AppLocalizations.of(context)!;
    switch (page) {
      case MusicCollection():
        final reference = PlaylistReference(
            kind: PlaylistSourceKind.public,
            playlistId: page.id,
            displayTitle: page.title,
            profileId: session.profileId);
        final tracks = musicTrackResults(
                page.tracks
                    .where((track) =>
                        !track.filterHide &&
                        !visibility.isHiddenInPlaylist(
                            reference, track.videoId))
                    .toList(),
                showHidden: false)
            .visible;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Align(
                alignment: AlignmentDirectional.centerStart,
                child: _artwork(page.thumbnails)),
            const SizedBox(height: 12),
            Text(page.title, style: Theme.of(context).textTheme.titleLarge),
            Text(page.artists.join(', ')),
            const SizedBox(height: 12),
            LinearProgressIndicator(
                semanticsLabel: locals.musicSelectionLoading(page.title)),
            for (final (track, _) in tracks.take(12))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(track.title),
                subtitle: Text(track.artists.join(', ')),
              ),
          ],
        );
      case MusicArtistPage(:final artist, :final description):
        final name = _artistName(artist);
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: ChannelAvatar(
                musicArtwork: true,
                instanceOnly: true,
                name: artist.name,
                images: artist.thumbnails,
                size: 56,
              ),
            ),
            const SizedBox(height: 12),
            Text(name, style: Theme.of(context).textTheme.titleLarge),
            if (description != null)
              Text(description, maxLines: 3, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            LinearProgressIndicator(
                semanticsLabel: locals.musicSelectionLoading(name)),
          ],
        );
      default:
        return const Center(child: CircularProgressIndicator());
    }
  }

  Future<void> _openCollection(String id,
      {bool retrying = false,
      bool forceRefresh = false,
      bool knownPublic = false}) async {
    await _run((generation, session) async {
      final playlistId = id.startsWith('VL') ? id.substring(2) : id;
      final previous = _collectionLoader;
      if (retrying &&
          _collection?.loadingComplete == false &&
          previous != null &&
          previous.reference?.playlistId == playlistId) {
        _collectionLoadGeneration = generation;
        await previous.retry();
        if (previous.error case final error?) throw error;
        return;
      }

      late final PlaylistLoadSession loader;
      bool current() =>
          _active(_collectionLoadGeneration, session) &&
          identical(_collectionLoader, loader);
      void progress(MusicCollection snapshot) {
        // Keep a complete snapshot visible until the refresh is complete.
        if (current() &&
            (snapshot.loadingComplete ||
                (_collection?.loadingComplete != true &&
                    snapshot.tracks.length >=
                        (_collection?.tracks.length ?? 0)))) {
          setState(() {
            _clearCatalogPagePreview();
            _collection = snapshot;
          });
        }
      }

      final catalog = musicCatalogService;
      final owner = db;
      final scope = MusicLibrarySession(context.read<AppCubit>());
      final primary = _effectiveMusicPrimary(session);
      final proxyRevision = NetworkProxy.instance.revision;
      final reference = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: playlistId,
          profileId: session.profileId);
      final visibility = MusicVisibility.forProfile(owner, session.profileId);
      final saved = !knownPublic && _isSavedPublicPlaylist(id);
      WatchVideoAccount? account;
      var refresh = forceRefresh;
      loader = PlaylistLoadSession.progressive(
          playlist: Playlist(
              title: id, playlistId: playlistId, author: '', videoCount: 0),
          database: owner,
          reference: reference,
          browserIsActive: current,
          ownerIsActive: () =>
              scope.isCurrent &&
              identical(owner, db) &&
              identical(catalog, musicCatalogService) &&
              !NetworkProxy.instance.isChanging &&
              NetworkProxy.instance.revision == proxyRevision &&
              ActivityInstanceRoute.primaryFor(
                      owner, InstanceActivity.music, scope.app.state.server) ==
                  primary,
          fetch: (publish, isCurrent) async {
            final refreshing = refresh;
            refresh = true;
            void accept(MusicCollection snapshot, {bool finished = false}) {
              if (!isCurrent()) return;
              if (snapshot.id != playlistId ||
                  account != null && snapshot.catalogAccount != account) {
                if (finished) throw const MusicPlaylistAccessChanged();
                return;
              }
              account ??= snapshot.catalogAccount;
              final videos = assignPlaylistEntryIds(
                  snapshot.tracks.map((track) => track.toVideo()));
              publish(
                  Playlist(
                      title: snapshot.title,
                      playlistId: snapshot.id,
                      author: snapshot.artists.join(', '),
                      videoCount: snapshot.videoCount ?? videos.length,
                      isListed: snapshot.isListed,
                      updated: snapshot.updated,
                      videos: videos
                          .where((video) => !visibility.isHiddenInPlaylist(
                              reference, video.videoId))
                          .toList()),
                  complete: snapshot.loadingComplete);
              if (finished && current()) {
                setState(() {
                  _collection = snapshot;
                  _failure = null;
                });
              } else {
                progress(snapshot);
              }
            }

            final collection = await (knownPublic
                ? catalog.getPublicPlaylistWithPreview(id,
                    isCurrent: isCurrent,
                    onProgress: accept,
                    onPreview: (preview, validFor) => _showCatalogPagePreview(
                        preview, validFor, generation, session))
                : saved
                    ? catalog.getSavedPlaylistProgressively(id,
                        isCurrent: isCurrent,
                        onProgress: accept,
                        forceRefresh: refreshing)
                    : catalog.getPlaylistProgressively(id,
                        isCurrent: isCurrent, onProgress: accept));
            accept(collection, finished: true);
          });
      _collectionLoader = loader;
      _collectionLoadGeneration = generation;
      await loader.retry();
      if (loader.error case final error?) throw error;
    },
        () => _openCollection(id,
            retrying: _collection != null,
            forceRefresh: true,
            knownPublic: knownPublic),
        browse: !retrying,
        playlistId: id);
  }

  void _openPlaylistFind() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _findingPlaylist = true);
    _playlistFindInput.requestFocus();
  }

  void _resetPlaylistFind() {
    if (!_findingPlaylist) return;
    _findingPlaylist = false;
    _playlistFindInput.unfocus();
    _playlistFindQuery.clear();
  }

  void _closePlaylistFind() {
    setState(_resetPlaylistFind);
    _playlistFindButton.requestFocus();
  }

  Future<void> _openArtist(String id,
      {String? name, String? selectedId, bool fromSong = false}) async {
    if (!_loading &&
        (_artistPage?.artist.id == id ||
            _artistReleases?.requestedArtistId == id)) {
      return;
    }
    var selected = selectedId;
    await _run(
      (generation, session) async {
        bool current() => _active(generation, session);
        final proxyRevision = NetworkProxy.instance.revision;
        final server = _effectiveMusicPrimary(session);
        Future<MusicArtistPage> loadOverview(String artistId,
            {String? artistName}) async {
          try {
            return await musicCatalogService.getArtistOverviewWithPreview(
                artistId,
                artistName: artistName,
                fromSong: fromSong,
                expectedServer: server,
                isCurrent: current,
                onPreview: (preview, validFor) => _showCatalogPagePreview(
                    preview, validFor, generation, session));
          } on InvidiousServiceError catch (error) {
            if (fromSong &&
                artistName != null &&
                artistName.trim().isNotEmpty &&
                ContentLink.completeWebAddress(artistName) == null &&
                isUnavailableArtistProfile(error)) {
              return MusicArtistPage(
                  artist: MusicArtist(id: artistId, name: artistName),
                  topicRecentUploads: const [],
                  loadsUploadsSeparately: true);
            }
            if (error.statusCode == 404 && !musicDiscoveryMustStop(error)) {
              throw _ArtistOverviewNotFound(session, server, proxyRevision,
                  _topicSearchQuery(artistName));
            }
            rethrow;
          }
        }

        MusicArtistPage artist;
        try {
          artist = await loadOverview(selected ?? id,
              artistName: selected == null ? name : null);
        } on MusicArtistChoiceRequired catch (choice) {
          if (!current()) return;
          setState(() => _loading = false);
          final chosen = await _chooseArtistChannel(choice.matches);
          if (!mounted || !current()) return;
          if (chosen == null) {
            final route = ModalRoute.of(context);
            if (widget.artistFromSong &&
                _browseHistory.isEmpty &&
                _canReturnToBrowseCaller(route)) {
              if (route!.isCurrent) await route.navigator?.maybePop();
            } else {
              _backToSearch();
            }
            return;
          }
          selected = chosen;
          setState(() => _loading = true);
          artist = await loadOverview(chosen);
        }
        if (current()) {
          if (_topicSearchQuery(artist.artist.name) case final label?
              when fromSong) {
            artist = MusicArtistPage(
              artist: MusicArtist(
                  id: artist.artist.id,
                  name: label,
                  thumbnails: artist.artist.thumbnails),
              songs: artist.songs,
              albums: artist.albums,
              singles: artist.singles,
              loadsUploadsSeparately: artist.loadsUploadsSeparately,
              topicRecentUploads: artist.topicRecentUploads ?? const [],
            );
          }
          final releases =
              _ArtistReleaseListing(artist, id, server, fromSong: fromSong);
          setState(() {
            _artistPage = artist;
            _artistReleases = releases;
          });
          if (artist.loadsUploadsSeparately) {
            unawaited(_loadArtistUploads(artist.artist.id, releases, session));
          }
          unawaited(_loadArtistReleases(artist.artist.id, releases, session));
        }
      },
      () =>
          _openArtist(id, name: name, selectedId: selected, fromSong: fromSong),
      browse: true,
    );
  }

  Future<String?> _chooseArtistChannel(List<MusicArtistMatch> matches) {
    final locals = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    return showDialog<String>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) => Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: AlertDialog(
          title: Text(locals.musicArtistChooseChannel),
          scrollable: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final match in matches)
                ListTile(
                  key: ValueKey(('music-artist-match', match.artist.id)),
                  leading: ChannelAvatar(
                    name: match.artist.name,
                    images: match.artist.thumbnails,
                    size: 44,
                    musicArtwork: true,
                    instanceOnly: true,
                  ),
                  title: Text(match.artist.name),
                  subtitle: Text([
                    if (match.subscriberCount case final subscribers?)
                      locals.nSubscribers(material.formatDecimal(subscribers)),
                    match.artist.id,
                  ].join('\n')),
                  onTap: () => Navigator.of(context).pop(match.artist.id),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(locals.cancel),
            ),
          ],
        ),
      ),
    );
  }

  bool _artistListingCurrent(_ArtistReleaseListing listing, AppState session) =>
      _sameSession(session) &&
      !listing.retired &&
      !NetworkProxy.instance.isChanging &&
      identical(listing.proxy, NetworkProxy.instance.config) &&
      (identical(_artistReleases, listing) ||
          _browseHistory.any((page) => identical(page.releases, listing)));

  Future<void> _loadArtistUploads(
    String artistId,
    _ArtistReleaseListing listing,
    AppState session,
  ) async {
    final continuation = listing.uploadContinuation;
    final loadPlaylist = listing.loadMoreUploadsPlaylist;
    final generation = _generation;
    final paging = continuation != null || loadPlaylist != null;
    final revision = listing.pageRevision;
    bool ownsPage() => !paging || revision == listing.pageRevision;
    final route = ModalRoute.of(context);
    bool current() =>
        _artistListingCurrent(listing, session) &&
        ownsPage() &&
        (!paging || (generation == _generation && route?.isCurrent != false));
    if (!current() ||
        listing.uploadsLoading ||
        (!paging &&
            listing.uploadsPrepared &&
            !listing.topicUploadsUnavailable)) {
      return;
    }
    if (_artistUploadCooldown != null) {
      setState(() => listing.uploadsFailed = true);
      return;
    }
    setState(() {
      listing.uploadsLoading = true;
      listing.uploadsFailed = false;
      listing.uploadsFailure = null;
    });
    try {
      final page = loadPlaylist != null
          ? await loadPlaylist(current)
          : await musicCatalogService.getArtistUploadsPage(
              artistId,
              continuation: continuation,
              topicRecentUploads: listing.topicRecentUploads,
              songArtist: listing.fromSong ? listing.artist.name : null,
              expectedServer: listing.server,
              isCurrent: current,
            );
      if (!current()) return;
      listing.uploadsPrepared = true;
      listing._showsRecentUploads = page.recent;
      listing.topicUploadsUnavailable = page.topicUploadsUnavailable;
      final seen = {for (final track in listing.uploads) track.videoId};
      final added = page.songs.where((song) => seen.add(song.videoId)).toList();
      listing.uploads = [...listing.uploads, ...added];
      final advanced = listing.uploadProgress.accept(page.sourceSignature,
          hadItems: page.songs.isNotEmpty, addedItems: added.isNotEmpty);
      listing.loadMoreUploadsPlaylist = advanced ? page.loadMorePlaylist : null;
      if (continuation != null) {
        listing.requestedUploadContinuations.add(continuation);
      }
      listing.uploadContinuation = advanced &&
              !listing.requestedUploadContinuations.contains(page.continuation)
          ? page.continuation
          : null;
    } catch (error) {
      if (current()) {
        listing.uploadsFailed = true;
        listing.uploadsFailure = error;
        final delay = error is InvidiousServiceError
            ? error.localRetryAfterFor(listing.server?.url)
            : null;
        if (delay != null && delay > Duration.zero) {
          _artistUploadCooldown?.cancel();
          _artistUploadCooldown = Timer(delay, () {
            if (mounted) setState(() => _artistUploadCooldown = null);
          });
        }
      }
    } finally {
      if (ownsPage()) {
        listing.uploadsLoading = false;
        if (mounted && identical(_artistReleases, listing)) setState(() {});
      }
    }
  }

  Future<void> _loadArtistReleases(
      String artistId, _ArtistReleaseListing listing, AppState session,
      {bool Function()? canAppend}) async {
    final continuation = listing.continuation;
    final revision = listing.pageRevision;
    bool ownsPage() => continuation == null || revision == listing.pageRevision;
    final generation = _generation;
    final route = ModalRoute.of(context);
    bool current() =>
        _artistListingCurrent(listing, session) &&
        ownsPage() &&
        (continuation == null ||
            (generation == _generation && route?.isCurrent != false));
    if (!current() ||
        listing.loading ||
        (listing.prepared && continuation == null)) {
      return;
    }
    if (_artistReleaseCooldown != null) {
      setState(() => listing.failed = true);
      return;
    }
    setState(() {
      listing.loading = true;
      listing.failed = false;
    });
    try {
      final page = await musicCatalogService.getArtistReleases(artistId,
          continuation: continuation,
          expectedServer: listing.server,
          isCurrent: current);
      if (!current() || canAppend?.call() == false) return;
      final previousCount = listing.releases.length;
      for (final release in page.releases) {
        listing.releases.putIfAbsent(release.id, () => release);
      }
      final advanced = listing.releaseProgress.accept(page.sourceSignature,
          hadItems: page.releases.isNotEmpty,
          addedItems: listing.releases.length > previousCount);
      if (continuation != null) {
        listing.requestedContinuations.add(continuation);
      }
      listing.continuation = advanced &&
              !listing.requestedContinuations.contains(page.continuation)
          ? page.continuation
          : null;
      listing.prepared = true;
    } on MusicCatalogUnsupported {
      if (!current()) return;
      listing.continuation = null;
      listing.prepared = true;
    } catch (error) {
      if (!current()) return;
      listing.failed = true;
      final delay = error is InvidiousServiceError
          ? error.localRetryAfterFor(listing.server?.url)
          : null;
      if (delay != null && delay > Duration.zero) {
        _artistReleaseCooldown?.cancel();
        _artistReleaseCooldown = Timer(delay, () {
          if (mounted) setState(() => _artistReleaseCooldown = null);
        });
      }
    } finally {
      if (ownsPage()) {
        listing.loading = false;
        if (mounted &&
            (identical(_artistReleases, listing) ||
                _artistReleaseCooldown != null)) {
          setState(() {});
        }
      }
    }
  }

  Future<void> _openSong(String id,
      {Duration startAt = Duration.zero,
      bool Function()? selectionCurrent}) async {
    _linkedSongAttempt = null;
    _linkedSongStage = RecordingFailureStage.metadata;
    final route = ModalRoute.of(context);
    await _run((generation, session) async {
      final owner = db;
      bool current() {
        if (selectionCurrent?.call() == false ||
            !identical(owner, db) ||
            owner.profileId != session.profileId ||
            !_active(generation, session) ||
            _abandonedSongRequest == generation) {
          return false;
        }
        if (route == null || route.isCurrent) return true;
        if (!route.isFirst) _abandonedSongRequest = generation;
        return false;
      }

      try {
        unawaited(context
            .read<PlayerCubit>()
            .prepareSponsorSegments(id)
            .onError((_, stackTrace) => []));
      } catch (_) {
        // Optional SponsorBlock work must not delay a song link.
      }
      final index = widget.startIndex;
      final shelf = index < 0 ? null : widget.queue.elementAtOrNull(index);
      final known =
          shelf?.videoId == id ? MusicScreen._songEntry(shelf!) : null;
      if (known != null &&
          (known.canRoutePublicly || known.watchSource != null)) {
        // Catalog rows already carry display metadata and source evidence.
        // Let the player own the whole attempt budget from metadata to audio.
        final occurrence = assignPlaybackQueueIds(widget.queue)[index];
        final selected = known.copyWith(queueEntryId: occurrence.queueEntryId);
        setState(() => _resolvedSong = selected);
        Future<void> play(bool Function()? ownsRequest) =>
            _playVideos([selected],
                startIndex: 0,
                queueTitle: widget.queueTitle,
                cardOrigin: widget.cardOrigin,
                startAt: startAt,
                songTap: true,
                resultSong: true,
                songLauncher: route,
                selectionCurrent: ownsRequest);
        if (isTv || widget.songLaunch != null) {
          // The originating row, or the TV player, already owns this tap.
          await play(selectionCurrent);
        } else {
          final player = context.read<PlayerCubit>();
          final playbackSession = MusicLibrarySession(context.read<AppCubit>());
          await player.selectMusicOccurrence(
              MusicSelectionOccurrence(
                  source: this,
                  id: playbackQueueId(selected),
                  title: selected.musicMetadata!.title,
                  entry: selected),
              play,
              isCurrent: () =>
                  playbackSession.isCurrent &&
                  (route?.isActive == false || current()));
        }
        return;
      }
      final saved = prefersServerForSong(owner, id)
          ? null
          : await prepareDownloadedPlaybackVideo(
              database: owner,
              video: Video(videoId: id),
              server: session.server,
              audioOnly: true,
              isCurrent: current);
      if (!current()) return;
      final selected =
          session.server ?? saved?.playbackConnection?.preferredServer;
      _linkedSongAttempt = selected;
      final savedMusic = saved?.musicMetadata;
      late final Video resolved;
      try {
        final song = savedMusic != null &&
                selected != null &&
                saved?.playbackConnection?.matches(selected) == true
            ? _savedSong(saved!, current)
            : await _loadLinkedSong(id, current);
        final metadata = song.toVideo();
        final loaded = song.playbackVideo;
        resolved = loaded != null && loaded.videoId == song.videoId
            ? loaded.preservingMusicMetadataFrom(metadata)
            : metadata;
      } catch (error) {
        if (!current() ||
            shelf == null ||
            shelf.videoId != id ||
            classifyMusicAlternateFailure(error) !=
                MusicAlternateUploadStatus.exhausted) {
          rethrow;
        }
        final known = MusicScreen._songEntry(shelf);
        if (!PlayerCubit.supportsPlaybackBackup(known) ||
            !musicVideoAllowed(known) ||
            MusicVideoRecording.fromSong(known) == null) {
          rethrow;
        }
        // A shelf can still identify this recording after its upload goes
        // away. Start the normal player selection with fresh source admission.
        resolved = known.copyWith(
            formatStreams: null,
            adaptiveFormats: null,
            dashUrl: null,
            hlsUrl: null,
            playbackConnection: null,
            backendPlayback: null,
            playbackSourceId: null);
      }
      if (!current()) return;
      setState(() {
        _retryingSong = false;
        _resolvedSong = resolved;
      });
      final fromShelf = shelf?.videoId == resolved.videoId;
      var selectedSong = resolved;
      if (fromShelf) {
        final occurrence = assignPlaybackQueueIds(widget.queue)[index];
        selectedSong = resolved.copyWith(
            queueEntryId: occurrence.queueEntryId,
            musicMetadata: resolved.musicMetadata
                ?.withAlbumFrom(occurrence.musicMetadata));
      }
      _linkedSongStage = RecordingFailureStage.audio;
      _linkedSongAttempt =
          (selectedSong.playbackConnection ?? selectedSong.backendPlayback)
                  ?.server ??
              _linkedSongAttempt;
      await _playVideos([selectedSong],
          startIndex: fromShelf ? 0 : null,
          queueTitle: fromShelf ? widget.queueTitle : null,
          cardOrigin: fromShelf ? widget.cardOrigin : null,
          startAt: startAt,
          songTap: fromShelf,
          resultSong: fromShelf,
          songLauncher: route,
          selectionCurrent: selectionCurrent);
    }, () => _openSong(id, startAt: startAt));
  }

  Future<MusicTrack> _loadLinkedSong(String id, bool Function() isCurrent) =>
      musicCatalogService.getSong(id,
          loadObserver: VideoLoadObserver(
              isCurrent: isCurrent,
              onRetry: () {
                if (isCurrent()) setState(() => _retryingSong = true);
              }));

  MusicTrack _savedSong(Video saved, bool Function() isCurrent) {
    final music = saved.musicMetadata!;
    var artwork = songCovers(music.thumbnails);
    var credits = music.artistCredits;
    void useMatchingCredits(List<MusicArtistCredit> candidate) {
      if (!credits.any((credit) => credit.id != null) &&
          candidate.any((credit) => credit.id != null) &&
          candidate.artistNames.join(', ') == music.artist) {
        credits = candidate;
      }
    }

    useMatchingCredits(widget.artistCredits);
    if (artwork.isEmpty || !credits.any((credit) => credit.id != null)) {
      try {
        final cached = RecommendationCandidates(db, isCurrent: isCurrent)
            .localMusic(ids: {saved.videoId}, limit: 1).firstOrNull;
        if (artwork.isEmpty && cached != null) artwork = cached.thumbnails;
        if (cached != null) useMatchingCredits(cached.artistCredits);
        // A legacy bookmark can take precedence over a newer matched listen.
        if (!credits.any((credit) => credit.id != null)) {
          useMatchingCredits(db
                  .getHistoryVideoByVideoId(saved.videoId)
                  ?.musicMetadata
                  ?.artistCredits ??
              const []);
        }
      } catch (_) {
        // Optional catalog labels never prevent playback of an admitted file.
      }
    }
    return MusicTrack(
        videoId: saved.videoId,
        versionOrigin: music.versionOrigin,
        watchSource: saved.watchSource,
        isListed: saved.isListed,
        title: music.title,
        artists: [music.artist],
        artistCredits: credits,
        uploaderChannelUrl: saved.authorUrl,
        albumTitle: music.album,
        albumPlaylistId: music.albumPlaylistId,
        durationSeconds: saved.lengthSeconds,
        isArtTrack: music.isArtTrack,
        thumbnails: artwork,
        videoThumbnails: saved.videoThumbnails,
        playbackVideo: saved);
  }

  Future<void> _play(List<MusicTrack> tracks,
          {PlaylistReference? reference,
          String? queueTitle,
          int? startIndex,
          Duration startAt = Duration.zero,
          bool songTap = false,
          bool collectionDetail = false}) =>
      _playVideos(tracks.map((track) => track.toVideo()).toList(),
          reference: reference,
          queueTitle: queueTitle,
          startIndex: startIndex,
          startAt: startAt,
          songTap: songTap,
          collectionDetail: collectionDetail);

  Future<void> _playVideos(List<Video> videos,
      {PlaylistReference? reference,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      String? queueTitle,
      int? startIndex,
      Duration startAt = Duration.zero,
      bool shuffleOnce = false,
      bool songTap = false,
      bool collectionDetail = false,
      ModalRoute<dynamic>? songLauncher,
      bool resultSong = false,
      bool Function()? selectionCurrent,
      MusicCardOrigin? cardOrigin}) async {
    final session = context.read<AppCubit>().state;
    if (videos.isEmpty ||
        !_sameSession(session) ||
        selectionCurrent?.call() == false) {
      return;
    }
    widget.songLaunch?._accepted = true;
    if (songLauncher != null && isTv) {
      final player = context.read<PlayerCubit?>();
      final playbackSession = MusicLibrarySession(context.read<AppCubit>());
      final page = _MusicTvPlayer(
          videos: videos,
          startIndex: startIndex ?? 0,
          startAt: startAt,
          queueTitle: queueTitle,
          songTap: songTap,
          collectionDetail: collectionDetail,
          resultSong: resultSong,
          cardOrigin: cardOrigin,
          resultSongIsCurrent:
              selectionCurrent ?? () => playbackSession.isCurrent);
      if (player != null &&
          player.ownsAudioDecoder &&
          (songTap || resultSong)) {
        setState(() => _tvSong = page.presentation(player));
        await page.startSelection(player);
      } else {
        setState(() => _tvSong = page);
      }
      return;
    }
    final request = ++_playRequest;
    final generation = _generation;
    final intent = _searchIntentRevision;
    bool current() =>
        request == _playRequest &&
        intent == _searchIntentRevision &&
        _active(generation, session);
    try {
      await MusicScreen._playTracks(context, videos,
          reference: reference,
          playlistLoader: playlistLoader,
          continueMix: continueMix,
          queueTitle: queueTitle,
          cardOrigin: cardOrigin,
          startIndex: startIndex,
          startAt: startAt,
          shuffleOnce: shuffleOnce,
          songTap: songTap,
          collectionDetail: collectionDetail,
          songLauncher: songLauncher,
          resultSong: resultSong,
          onReturnAfterCommit: () =>
              widget.songLaunch?._returningToSource = true,
          isCurrent: selectionCurrent ?? current);
    } catch (_) {
      if (!mounted || !current() || ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      if (songLauncher != null || songTap) rethrow;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context)!.musicPlaybackError)));
    }
  }

  void _backToSearch({bool clearHistory = false}) {
    _generation++;
    setState(() {
      _clearSongSelection();
      _resetPlaylistFind();
      if (clearHistory) _browseHistory.clear();
      if (_browseHistory.isNotEmpty) {
        final previous = _browseHistory.removeLast();
        _collection = previous.collection;
        _collectionLoader = previous.loader;
        _collectionLoadGeneration = _generation;
        _artistPage = previous.artist;
        _artistReleases = previous.releases;
        _retry = previous.retry;
      } else {
        _collection = null;
        _collectionLoader = null;
        _artistPage = null;
        _artistReleases = null;
        if (_onlineListing?.retired == true) _onlineListing = null;
        _retry = null;
      }
      _clearCatalogPagePreview();
      _loading = false;
      _pendingPlaylistId = null;
      _browseRequest = false;
      _retryingSong = false;
      _failure = null;
    });
  }

  bool _canReturnToBrowseCaller(ModalRoute<Object?>? route) =>
      !_searched &&
      _hasDirectBrowseLink &&
      !widget.embedded &&
      _shortcutBack == null &&
      route != null &&
      !route.isFirst;

  Future<void> _returnToBrowseRoot(
      ModalRoute<Object?>? route, AppState session, int generation) async {
    bool current() =>
        _active(generation, session) &&
        TickerMode.of(context) &&
        identical(ModalRoute.of(context), route) &&
        route?.isCurrent != false;

    if (_returningToOrigin || !_hasBrowsePage || !current()) return;
    if (!_canReturnToBrowseCaller(route)) {
      _backToSearch(clearHistory: true);
      return;
    }

    // Retain the displayed detail while this route's own PopScope updates.
    // Other scopes can still veto the pop, and a newly opened route stays put.
    setState(() => _returningToOrigin = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!current() || !_canReturnToBrowseCaller(route)) return;
      await route!.navigator?.maybePop();
      if (!route.isActive) _generation++;
    } finally {
      if (mounted) setState(() => _returningToOrigin = false);
    }
  }

  Future<void> _resumeListening() async {
    final session = context.read<AppCubit>().state;
    if (_starting || !_sameSession(session)) return;
    final player = context.read<PlayerCubit>();
    final saved = player.savedSession;
    if (saved == null) return;
    setState(() => _starting = true);
    try {
      if (isTv) {
        await Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) =>
                _MusicTvPlayer(videos: saved.videos, resumeSession: true)));
      } else {
        await player.resumeSession(fromMusic: true);
      }
    } catch (_) {
      if (!mounted) return;
      if (_sameSession(session)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.musicPlaybackError)));
      }
    } finally {
      if (_sameSession(session)) setState(() => _starting = false);
    }
  }

  Widget _resumeAction() {
    bool active(PlayerState state) => !state.isHidden && state.hasVideo;
    bool showNowPlaying(PlayerState state) =>
        !isTv &&
        state.isAudio &&
        (state.currentlyPlaying?.musicMetadata != null ||
            state.offlineCurrentlyPlaying?.musicMetadata != null);

    return BlocBuilder<PlayerCubit, PlayerState>(
      buildWhen: (before, after) =>
          !active(before) ||
          !active(after) ||
          showNowPlaying(before) != showNowPlaying(after),
      builder: (context, state) {
        // Re-read the saved checkpoint when the preference changes.
        context.select((SettingsCubit settings) =>
            settings.state.musicRememberQueueAfterRestart);
        final player = context.read<PlayerCubit>();
        final locals = AppLocalizations.of(context)!;
        if (active(state)) {
          if (!showNowPlaying(state)) return const SizedBox.shrink();
          return TextButton.icon(
              key: const ValueKey('music-now-playing'),
              onPressed: player.showBigPlayer,
              icon: const Icon(Icons.graphic_eq),
              label: Text(locals.musicNowPlaying));
        }
        final saved = player.savedSession;
        if (saved == null || !saved.audio) return const SizedBox.shrink();
        final resume = TextButton.icon(
            key: const ValueKey('music-resume'),
            onPressed: _starting ? null : _resumeListening,
            icon: const Icon(Icons.play_arrow),
            label: Text(locals.musicResume));
        final deviceId = saved.currentDeviceId;
        if (deviceId != null) {
          final library = LocalMusicLibrary.instance;
          final savedPlaylistFile = !saved.offlineIds.contains(saved.currentId);
          unawaited(library.initialize());
          return ListenableBuilder(
              listenable: library,
              builder: (context, _) => (savedPlaylistFile
                          ? library.enabled && !library.unavailable
                          : library.acceptsSessionSelection(
                              saved.localSelectionId)) &&
                      (!library.loaded ||
                          localMusicTrackForPlayback(deviceId) != null)
                  ? resume
                  : const SizedBox.shrink());
        }
        final downloadId = saved.currentSavedDownloadId;
        if (downloadId != null) {
          final fingerprint = saved.offlineFingerprints[saved.currentId];
          if (fingerprint != null) {
            return readyMusicDownload(db, downloadId,
                        fingerprint: fingerprint) !=
                    null
                ? resume
                : const SizedBox.shrink();
          }
          final offline = db.getDownloadByVideoId(downloadId);
          if (offline?.downloadComplete == true &&
              offline?.musicMetadata != null) {
            return resume;
          }
        }
        return saved.videos.any((video) =>
                playbackQueueId(video) == saved.currentId &&
                video.musicMetadata != null &&
                (video.explicitMusicDownload == null ||
                    readyMusicDownload(db, video.videoId,
                            fingerprint: video.explicitMusicDownload) !=
                        null))
            ? resume
            : const SizedBox.shrink();
      },
    );
  }

  Widget _artwork(List<ImageObject> images) => SizedBox.square(
      dimension: 56,
      child: images.isEmpty
          ? const Icon(Icons.music_note)
          : Thumbnail(
              musicArtwork: true,
              images: images,
              instanceOnly: true,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(8)),
            ));

  MusicLibraryService get _artistAliases =>
      MusicLibraryService.forProfile(db, db.profileId);

  String _artistName(MusicArtist artist) => _artistAliases.artistDisplayName(
      MusicArtistIdentity.catalog(artist.id), artist.name);

  Widget _artistByline(List<String> names, List<MusicArtistCredit> credits,
      {bool interactive = true,
      bool fromSong = false,
      bool allowNameSearch = false}) {
    final library = _artistAliases;
    Widget artistSearch(List<MusicArtistCredit> artists) => MusicSongArtists(
          credits: artists,
          style: Theme.of(context).textTheme.bodyMedium,
          isCurrent: () => mounted && !_songSelection.active,
        );
    if (!interactive) {
      return Text(library.catalogArtistByline(names.join(', '), credits),
          maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    if (credits.every((credit) => credit.id == null)) {
      return allowNameSearch && credits.isNotEmpty
          ? artistSearch(credits)
          : Text(names.join(', '),
              maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        for (final credit in credits)
          if (credit.id case final id?)
            TextButton(
                style: TextButton.styleFrom(
                    padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
                onPressed: () =>
                    _openArtist(id, name: credit.name, fromSong: fromSong),
                child: Text(library.artistDisplayName(
                    MusicArtistIdentity.catalog(id),
                    fromSong ? credit.songArtistName : credit.name)))
          else if (allowNameSearch)
            artistSearch([credit])
          else
            Text(credit.name),
      ],
    );
  }

  void _clearSongSelection() {
    _songSelection.clear();
    _songSelectionRevision++;
  }

  void _closeSongSelection() => setState(_clearSongSelection);

  void _changeSongSelection(VoidCallback change) {
    final wasSelecting = _songSelection.active;
    setState(() {
      change();
      _songSelectionRevision++;
    });
    if (isTv && !wasSelecting && _songSelection.active) {
      _songSelectionCloseFocus.requestFocus();
    }
  }

  Widget _selectionBar({
    required List<_SelectableSong> rows,
    List<_SelectableSong>? matching,
    required bool Function() isCurrent,
    required String title,
    PlaylistReference? reference,
    MusicLibraryService? savedSongs,
  }) {
    final locals = AppLocalizations.of(context)!;
    _songSelection.retain(rows.map((row) => row.id));
    final revision = _songSelectionRevision;
    final selection = _songSelection.selectedRows(rows, (row) => row.id);
    final selected = [for (final row in selection) row.video];
    final matchingIds = (matching ?? rows).map((row) => row.id).toList();
    final removable = savedSongs != null &&
        selection.isNotEmpty &&
        selection.every((row) => switch (row.id) {
              ('artist-saved', String _) => true,
              _ => false,
            });
    bool current() =>
        mounted &&
        revision == _songSelectionRevision &&
        _songSelection.active &&
        selection.every((row) => _songSelection.contains(row.id)) &&
        isCurrent();
    return MusicSongSelectionBar(
      selected: selected,
      allSelected: _songSelection.allSelected(matchingIds),
      onToggleAll: matchingIds.isEmpty
          ? null
          : () =>
              _changeSongSelection(() => _songSelection.toggleAll(matchingIds)),
      onClose: _closeSongSelection,
      closeFocus: _songSelectionCloseFocus,
      isCurrent: current,
      recommendationSource: reference,
      removal: removable
          ? (
              label: locals.musicRemoveSelectedSavedSongs,
              run: () async {
                if (await confirmMusicSavedSongRemoval(
                      context,
                      savedSongs,
                      selected.map((video) => video.videoId).toList(),
                      isCurrent: current,
                    ) &&
                    mounted &&
                    revision == _songSelectionRevision &&
                    isCurrent()) {
                  _closeSongSelection();
                }
              },
            )
          : null,
      onPlay: (tracks) => MusicScreen.playCollectionTracks(
        context,
        tracks,
        queueTitle: title,
        recommendationSources:
            reference == null ? null : List.filled(tracks.length, reference),
        isCurrent: current,
      ),
    );
  }

  Widget _song(List<MusicTrack> queue, int index, MusicLayout layout,
      {required Object selectionId,
      Key? rowKey,
      bool Function()? isResultCurrent,
      int? preloadIndex,
      bool allowPreload = true,
      bool likelySearchResult = false,
      bool numbered = true,
      bool resultSong = false,
      String? section,
      PlaylistReference? reference,
      Future<void> Function({bool songTap})? onPlay,
      MusicPlaylistInstanceSelection? onPlayOnInstance,
      bool Function()? isPlaylistOccurrenceCurrent,
      String? queueTitle,
      List<CommunityMatch> matches = const [],
      bool collectionDetail = false,
      Video? playlistEntry,
      Video? offlineSong}) {
    final track = queue[index];
    final video = offlineSong ?? playlistEntry ?? track.toVideo();
    final sourceIndex = track.playlistIndex;
    final displayPosition =
        (sourceIndex != null && sourceIndex >= 0 ? sourceIndex : index) + 1;
    final row = '${section ?? (numbered ? '' : 'search-')}$index';
    final selecting = _songSelection.active;
    final selected = _songSelection.contains(selectionId);
    final generation = _generation;
    final intent = _searchIntentRevision;
    bool currentRow() =>
        mounted &&
        generation == _generation &&
        intent == _searchIntentRevision &&
        isResultCurrent?.call() != false;
    final occurrence = MusicSelectionOccurrence(
      source: (_searchScrollScope, generation, intent),
      id: selectionId,
      title: track.title,
      entry: video,
    );
    void select() {
      if (!currentRow()) return;
      _queryFocus.unfocus();
      _playlistFindInput.unfocus();
      _changeSongSelection(() => _songSelection.start(selectionId));
    }

    void toggleSelection() {
      if (currentRow()) {
        _changeSongSelection(() => _songSelection.toggle(selectionId));
      }
    }

    Future<void> play(
        {bool songTap = false, bool Function()? selectionCurrent}) {
      if (_findingPlaylist) _playlistFindInput.unfocus();
      if (resultSong) {
        return _playVideos([video],
            queueTitle: queueTitle,
            startIndex: 0,
            songTap: true,
            resultSong: true,
            selectionCurrent: selectionCurrent);
      }
      if (onPlay != null) return onPlay(songTap: songTap);
      return _play(queue,
          reference: reference,
          queueTitle: queueTitle,
          startIndex: index,
          songTap: songTap,
          collectionDetail: collectionDetail);
    }

    Future<void> playRow() => selectMusicRow(context, occurrence,
        (current) => play(songTap: true, selectionCurrent: current),
        isCurrent: currentRow);

    final actions = MusicLibraryActions(
      videos: [video],
      onPlayOnInstance: onPlayOnInstance,
      isCurrent:
          isResultCurrent == null ? isPlaylistOccurrenceCurrent : currentRow,
      onPlay: resultSong
          ? playRow
          : collectionDetail &&
                  offlineSong == null &&
                  reference != null &&
                  selectionId is String
              ? () => MusicScreen.playPlaylistRowFromMenu(
                  context, reference, selectionId, track.videoId, play)
              : play,
      onSelectSong: select,
      recommendationSource: reference,
      playlistVisibility: reference,
    );

    final tile = Builder(builder: (rowContext) {
      final hold = selecting
          ? null
          : () => actions.openSongMenu(rowContext, isCurrent: currentRow);
      return MusicSongHold(
          key: ValueKey((generation, intent, selectionId)),
          onHold: hold,
          onActivate: selecting ? toggleSelection : playRow,
          child: ListTile(
            selected: selected,
            minTileHeight: layout.compactRows ? kMinInteractiveDimension : null,
            minVerticalPadding: layout.compactRows ? 4 : null,
            leading: MusicSelectionRowIndicator(
              occurrence: occurrence,
              child: !numbered
                  ? SizedBox.square(
                      dimension: layout.compactRows ? 40 : 56,
                      child: CommunityMusicArtwork(
                          videoId: track.videoId,
                          music: track.musicMetadata,
                          durationSeconds: track.durationSeconds,
                          fallback: _artwork(track.displayThumbnails)),
                    )
                  : SizedBox.square(
                      dimension: 36,
                      child: Stack(fit: StackFit.expand, children: [
                        Center(child: Text('$displayPosition')),
                        VideoWatchProgress(videoId: track.videoId),
                      ])),
            ),
            title: MusicStatusTitle.song(
                video: video,
                child: Text(track.title,
                    maxLines: layout.titleLines(2),
                    overflow: TextOverflow.ellipsis)),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _artistByline(
                    track.artists,
                    track.artistCredits.withTopicUploader(
                        video.author, video.authorId, video.authorUrl),
                    interactive: !selecting,
                    fromSong: true,
                    allowNameSearch: offlineSong == null && !isTv),
                if (!numbered && track.albumTitle != null)
                  Text(track.albumTitle!,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                if (matches.isNotEmpty) CommunityMatchLabels(matches: matches),
                if (collectionDetail &&
                    !selecting &&
                    offlineSong == null &&
                    reference != null &&
                    selectionId is String)
                  SkippedMusicVersionButton(
                      occurrenceId: selectionId,
                      videoId: track.videoId,
                      playlist: reference),
              ],
            ),
            trailing: selecting
                ? MusicSongSelectButton(
                    selected: selected, onPressed: toggleSelection)
                : actions,
            onLongPress: hold,
            onTap: selecting ? toggleSelection : playRow,
          ));
    });
    return MusicSongRowSwipe(
      key: rowKey ?? ValueKey('music-song-$row-${track.videoId}'),
      onAction: selecting
          ? null
          : (action) async {
              if (!currentRow()) return;
              await MusicLibraryActions.queueSong(context, video, action,
                  recommendationSource: reference);
            },
      child: preloadIndex == null
          ? tile
          : MusicBrowsePreload(
              song: video,
              index: preloadIndex,
              likelySearchResult: likelySearchResult,
              allowPreload: allowPreload,
              occurrence: occurrence,
              isCurrent: () =>
                  currentRow() &&
                  !_songSelection.active &&
                  (!resultSong ||
                      (_onlineListing?.connectionCurrent == true &&
                          _onlineListing!.query ==
                              _onlineSearch.text.trim())) &&
                  isPlaylistOccurrenceCurrent?.call() != false,
              child: tile),
    );
  }

  Widget _libraryResults(Set<MusicLibrarySearchType> categories) {
    final session = context.read<AppCubit>().state;
    final intent = _searchIntentRevision;
    final types =
        _libraryLyricsMode ? const {MusicLibrarySearchType.lyrics} : categories;
    final revision = _libraryResultRevision;
    bool current() =>
        _sameSession(session) &&
        intent == _searchIntentRevision &&
        _searchingLibrary;
    return ValueListenableBuilder<String>(
      key: ValueKey(_searchSessionRevision),
      valueListenable: _libraryQuery,
      builder: (context, query, _) => MusicLibrarySearchResults(
        query: query,
        types: types,
        active: _searchingLibrary && TickerMode.of(context),
        controller: _librarySearchScroll,
        searchFocusNode: _librarySearchFocus,
        songSelection: _songSelection,
        selectionRevision: _songSelectionRevision,
        selectionCloseFocus: _songSelectionCloseFocus,
        changeSelection: _changeSongSelection,
        scrollKey: PageStorageKey((
          _searchScrollScope,
          _searchSessionRevision,
          MusicSearchSource.library,
          revision,
        )),
        isSessionCurrent: current,
        isCurrent: () =>
            current() &&
            _libraryResultRevision == revision &&
            _librarySearch.text == query,
      ),
    );
  }

  Widget _results(MusicLayout layout, Set<MusicLibrarySearchType> categories) {
    final online =
        _searchingLibrary ? null : _onlineResultsWithSuggestions(layout);
    if (!_canSwitchSearchSource || !_visitedLibrarySearch) return online!;
    // Keep verified file results ready when returning to Library. The inactive
    // adapter has no attached list that navigation reselect could scroll.
    return Stack(fit: StackFit.expand, children: [
      if (online != null) online,
      Offstage(
        key: const ValueKey('music-search-library-source'),
        offstage: !_searchingLibrary,
        child: KeyedSubtree(
          key: const ValueKey('music-search-library-viewport'),
          child: _libraryResults(categories),
        ),
      ),
    ]);
  }

  Widget _onlineResultsWithSuggestions(MusicLayout layout) {
    final suggestions = _onlineSuggestions;
    final showSuggestions = suggestions != null && suggestions.isCurrent();
    final hideResults = showSuggestions || _editingListedQuery;
    // Cover results while editing and retain their scroll position for Back.
    return Stack(fit: StackFit.expand, children: [
      Offstage(
        offstage: hideResults,
        child: ExcludeFocus(
          excluding: hideResults,
          child: TickerMode(
            enabled: !hideResults,
            child: KeyedSubtree(
              key: const ValueKey('music-search-online-viewport'),
              child: ListenableBuilder(
                listenable: _artistAliases.changes,
                builder: (_, __) => _onlineResults(layout),
              ),
            ),
          ),
        ),
      ),
      if (!showSuggestions && hideResults)
        _onlineSearchPrompt(AppLocalizations.of(context)!),
      if (showSuggestions)
        ListView.builder(
          key: const ValueKey('music-search-suggestions'),
          primary: false,
          itemCount: suggestions.items.length,
          itemBuilder: (context, index) {
            final suggestion = suggestions.items[index];
            return SearchSuggestionTile(
              suggestion: suggestion,
              onSubmit: () => _useOnlineSuggestion(suggestion, submit: true),
              onFill: () => _useOnlineSuggestion(suggestion, submit: false),
            );
          },
        ),
    ]);
  }

  Widget _onlineResults(MusicLayout layout) {
    final locals = AppLocalizations.of(context)!;
    final collection = _collection;
    if (collection != null) {
      final results = Builder(
          builder: (context) =>
              _collectionResults(context, collection, layout));
      final source = collection.catalogAccount;
      return source == null
          ? results
          : ServerScope(server: source.resolve(db), child: results);
    }
    final catalogPreview = _catalogPagePreview;
    if (_loading &&
        catalogPreview != null &&
        catalogPreview.generation == _generation) {
      return Builder(builder: catalogPreview.build);
    }
    final listing = _onlineListing;
    final showingPreview = !_browseRequest &&
        listing != null &&
        listing.type == _type &&
        listing.connectionCurrent &&
        listing.query == _onlineSearch.text.trim() &&
        listing.hasPreview;
    if (_loading && !showingPreview) {
      return const Center(child: CircularProgressIndicator());
    }
    final failure = _failure;
    if (failure != null && !showingPreview) {
      final artistFailure = failure is _ArtistOverviewNotFound ? failure : null;
      final artistQuery = artistFailure?.query;
      final retryServer =
          _browseRequest ? listing?.backup : listing?.retryBackup;
      final coolingDown = _onlineCooldownErrorFor(retryServer) != null;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                artistFailure == null
                    ? _catalogError(failure, locals)
                    : _artistUploadsError(locals, artistFailure.server),
                textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: coolingDown &&
                          (!_browseRequest ||
                              (failure is InvidiousServiceError &&
                                  failure.isRateLimited))
                      ? null
                      : _retry,
                  icon: const Icon(Icons.refresh),
                  label: Text(locals.retry),
                ),
                if (artistFailure != null && artistQuery != null)
                  _artistSongSearchButton(locals, artistQuery,
                      isCurrent: () =>
                          identical(_failure, artistFailure) &&
                          _sameSession(artistFailure.session) &&
                          !NetworkProxy.instance.isChanging &&
                          NetworkProxy.instance.revision ==
                              artistFailure.proxyRevision),
                if (!_browseRequest &&
                    _onlineListing != null &&
                    isMusicBrowseConnectionFailure(failure))
                  const BrowseOfflineMusicButton(),
                if (!_browseRequest && listing != null)
                  ..._searchBackupActions(listing, locals),
              ],
            ),
          ]),
        ),
      );
    }
    final artistPage = _artistPage;
    if (artistPage != null) {
      return MusicPaginationScrollRegion(
          child: _artistResults(artistPage, layout));
    }
    if (listing == null || listing.retired) {
      return _onlineSearchPrompt(locals);
    }
    final scrollKey = PageStorageKey((
      _searchScrollScope,
      _searchSessionRevision,
      _onlineResultRevision,
      _type
    ));
    if (listing.type != _type) {
      return Center(child: Text(locals.musicNoResults));
    }
    final results = _onlineListingView(listing, scrollKey, locals, layout);
    final backup = listing.backup;
    return backup == null
        ? results
        : ServerScope(server: backup, child: results);
  }

  Widget _onlineSearchPrompt(AppLocalizations locals) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(locals.musicInvidiousSearchStart, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Text(locals.musicInvidiousConnection,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall),
        ]),
      ),
    );
  }

  void _onlineFilterChanged() {
    final listing = _onlineListing;
    if (listing == null) return;
    final refresh = listing.nextPage == 1 &&
        listing.pending != null &&
        listing.connectionCurrent &&
        !_browseRequest &&
        !_searchingLibrary &&
        listing.query == _onlineSearch.text.trim();
    setState(listing.retireFilteredPage);
    if (refresh) {
      unawaited(
          _submit(retryQuery: listing.query, backup: listing.retryBackup));
    }
  }

  void _retireCachedSearchPreview() {
    final listing = _onlineListing;
    if (mounted && listing != null && listing.cacheRemaining != null) {
      setState(listing.discardPreview);
    }
  }

  Widget _onlineListingView(_OnlineSearchListing listing, Key scrollKey,
      AppLocalizations locals, MusicLayout layout) {
    final session = context.read<AppCubit>().state;
    bool currentListing() =>
        _sameSession(session) &&
        !_searchingLibrary &&
        !_browseRequest &&
        !_hasBrowsePage &&
        _type == listing.type &&
        identical(_onlineListing, listing) &&
        listing.connectionCurrent &&
        listing.query == _onlineSearch.text.trim();
    final showingPreview = currentListing() && listing.hasPreview;
    final hits =
        showingPreview ? [...listing.hits, ...listing.preview] : listing.hits;
    final mixed = listing.type == MusicCatalogSearchType.all;
    final songsOnly = listing.type == MusicCatalogSearchType.songs;
    final artistsOnly = listing.type == MusicCatalogSearchType.artists;
    final fromSong = artistsOnly &&
        _songArtistLookup &&
        listing.query == widget.initialQuery?.trim();
    final artistMatches = _matchingSongArtists(listing.query, hits);
    final songs = musicTrackResults(
      [for (final hit in hits.whereType<MusicCatalogSongHit>()) hit.track],
      showHidden: _showCommunityHidden,
    );
    final matches = Map<MusicTrack, List<CommunityMatch>>.identity()
      ..addEntries(songs.visible.map((row) => MapEntry(row.$1, row.$2)));
    final visible = [
      for (final (index, hit) in hits.indexed)
        if (hit is MusicCatalogSongHit
            ? matches.containsKey(hit.track)
            : !songsOnly)
          (index, hit),
    ];
    final visibleSongs = [
      for (final (index, hit) in visible)
        if (hit is MusicCatalogSongHit) (index, hit.track)
    ];
    final queue = [for (final (_, track) in visibleSongs) track];
    final songIndices = {
      for (final (queueIndex, (sourceIndex, _)) in visibleSongs.indexed)
        sourceIndex: queueIndex,
    };
    Object songId(int index, MusicTrack track) => listing.paginated
        ? ('search', track.videoId)
        : ('search', index, track.videoId);
    bool currentHit(MusicCatalogSearchHit hit) =>
        currentListing() &&
        (listing.hits.any((current) => current.key == hit.key) ||
            (listing.hasPreview &&
                listing.preview.any((current) => current.key == hit.key)));
    final canContinue = listing.connectionCurrent &&
        (showingPreview ||
            (_canPageOnlineSearch &&
                listing.paginated &&
                listing.hasMore &&
                listing.query == _onlineSearch.text.trim()));
    if (visible.isEmpty &&
        songs.hidden == 0 &&
        !canContinue &&
        !_songSelection.active) {
      return Center(child: Text(locals.musicNoResults));
    }
    final albumPage = listing.type == MusicCatalogSearchType.albums;
    final headers = <Widget>[
      if (songs.hidden > 0)
        CommunityHiddenNotice(
          count: songs.hidden,
          showing: _showCommunityHidden,
          onToggle: () => setState(() {
            if (listing.nextPage > 1) listing.retireFilteredPage();
            _showCommunityHidden = !_showCommunityHidden;
          }),
        ),
      if (listing.correction case final phrase? when visible.isNotEmpty)
        Semantics(
            header: true,
            child: _sectionTitle(locals.musicSearchCloseMatches(phrase))),
      if (visible.isNotEmpty && mixed)
        Semantics(
            header: true, child: _sectionTitle(locals.musicSearchTopResult)),
      if (visible.isEmpty &&
          songs.hidden == 0 &&
          !((listing.verifiedSongsOnly || albumPage) &&
              listing.failure != null))
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
              switch (listing.type) {
                MusicCatalogSearchType.albums when canContinue =>
                  locals.musicSearchNoAlbumsOnPage,
                _ when listing.verifiedSongsOnly && canContinue =>
                  locals.musicSearchNoMatchesOnPage,
                _ => locals.musicNoResults,
              },
              textAlign: TextAlign.center),
        ),
    ];
    // A rebuild asks for the mounted rows. Index only as far as they reach.
    late final childIndices = <Key, int>{};
    var indexedRows = 0;
    int? childIndex(Key key) {
      while (indexedRows < visible.length && !childIndices.containsKey(key)) {
        final row = indexedRows++;
        childIndices.putIfAbsent(
            ValueKey(visible[row].$2.key), () => headers.length + row);
      }
      return childIndices[key];
    }

    final view = ListView.builder(
      key: scrollKey,
      itemCount: headers.length + visible.length + (canContinue ? 1 : 0),
      findChildIndexCallback:
          artistsOnly || listing.paginated ? childIndex : null,
      itemBuilder: (_, index) {
        if (index < headers.length) return headers[index];
        final row = index - headers.length;
        if (row == visible.length) return _onlinePageFooter(listing, locals);
        final (sourceIndex, hit) = visible[row];
        final key = listing.paginated || artistsOnly ? ValueKey(hit.key) : null;
        final fromPreview = sourceIndex >= listing.hits.length;
        switch (hit) {
          case MusicCatalogSongHit(:final track):
            final songIndex = songIndices[sourceIndex]!;
            return _song(queue, songIndex, layout,
                selectionId: songId(sourceIndex, track),
                rowKey: key,
                isResultCurrent: () => currentHit(hit),
                preloadIndex: listing.backup == null ? songIndex : null,
                allowPreload: !fromPreview,
                likelySearchResult: row == 0,
                numbered: false,
                queueTitle: locals.search,
                resultSong: true,
                matches: matches[track]!);
          case MusicCatalogArtistHit(:final artist):
            final original = fromSong
                ? _topicSearchQuery(artist.name) ?? artist.name
                : artist.name;
            final name = _artistAliases.artistDisplayName(
                MusicArtistIdentity.catalog(artist.id), original);
            return ListTile(
                key: key,
                leading: ChannelAvatar(
                    musicArtwork: true,
                    name: artist.name,
                    images: artist.thumbnails,
                    size: 56,
                    instanceOnly: true),
                title: MusicStatusTitle.bookmark(
                    kind: MusicLibraryKind.artist,
                    id: artist.id,
                    child: Text(name)),
                subtitle: artistMatches.length > 1 &&
                        artistMatches.containsKey(artist.id)
                    ? Text(artist.id)
                    : name == original
                        ? null
                        : Text(original),
                trailing: const Icon(Icons.chevron_right),
                onTap: _songSelection.active
                    ? null
                    : () {
                        if (currentHit(hit)) {
                          _openArtist(artist.id,
                              name: artist.name, fromSong: fromSong);
                        }
                      });
          case MusicCatalogAlbumHit(:final album):
            return ListTile(
                key: ValueKey(hit.key),
                leading: _artwork(album.thumbnails),
                title: MusicStatusTitle.bookmark(
                    kind: MusicLibraryKind.playlist,
                    id: album.id,
                    child: Text(album.title)),
                subtitle: album.artists.isEmpty
                    ? null
                    : Text(album.artists.join(', ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: _songSelection.active
                    ? null
                    : () {
                        if (currentHit(hit)) {
                          _openCollection(album.id, knownPublic: true);
                        }
                      });
          case MusicCatalogPlaylistHit(:final playlist):
            return ListTile(
                key: key,
                leading: _artwork(playlist.thumbnails),
                title: MusicStatusTitle.bookmark(
                    kind: MusicLibraryKind.playlist,
                    id: playlist.id,
                    child: Text(playlist.title)),
                subtitle:
                    playlist.author == null ? null : Text(playlist.author!),
                trailing: const Icon(Icons.chevron_right),
                onTap: _songSelection.active
                    ? null
                    : () {
                        if (currentHit(hit)) {
                          _openCollection(playlist.id, knownPublic: true);
                        }
                      });
        }
      },
    );
    return Column(children: [
      if (_songSelection.active)
        _selectionBar(
          rows: [
            for (final (index, track) in visibleSongs)
              (id: songId(index, track), video: track.toVideo()),
          ],
          title: locals.search,
          isCurrent: currentListing,
        ),
      Expanded(child: MusicPaginationScrollRegion(child: view)),
    ]);
  }

  String _catalogError(Object failure, AppLocalizations locals) =>
      failure is InvidiousServiceError && failure.isRateLimited
          ? locals.instanceRateLimitedHelp
          : locals.musicCatalogError;

  Iterable<Widget> _searchBackupActions(
      _OnlineSearchListing listing, AppLocalizations locals) sync* {
    for (final backup in listing.retryBackups) {
      yield OutlinedButton.icon(
        key: ValueKey(('music-search-on', backup.accountId)),
        onPressed: _onlineCooldownErrorFor(backup) != null
            ? null
            : () {
                if (identical(_onlineListing, listing) &&
                    listing.connectionCurrent &&
                    listing.retryBackups.contains(backup)) {
                  unawaited(_submit(retryQuery: listing.query, backup: backup));
                }
              },
        icon: const Icon(Icons.search),
        label: Text(locals.musicSearchOnInstance(backup.name.trim().isEmpty
            ? Uri.parse(backup.url).host
            : backup.name)),
      );
    }
  }

  Widget _onlinePageFooter(
      _OnlineSearchListing listing, AppLocalizations locals) {
    final firstPagePreview = listing.nextPage == 1 && listing.hasPreview;
    final failure = firstPagePreview ? _failure : listing.failure;
    final partialSongs = listing.verifiedSongsOnly &&
        listing.hasPreview &&
        (failure is InvidiousServiceError
            ? !failure.blocksFurtherFeedRequests
            : isMusicBrowseConnectionFailure(failure));
    final coolingDown = _onlineCooldownErrorFor(
            firstPagePreview ? listing.retryBackup : listing.backup) !=
        null;
    final canAutoPage =
        !firstPagePreview && listing.canAutoPage && !coolingDown;
    void loadPage() {
      if (!firstPagePreview) {
        unawaited(_loadMore(listing));
      } else if (identical(_onlineListing, listing) &&
          listing.connectionCurrent) {
        unawaited(
            _submit(retryQuery: listing.query, backup: listing.retryBackup));
      }
    }

    return MusicPaginationBoundary(
      onNearEnd: canAutoPage
          ? () => unawaited(_loadMore(listing, automatic: true))
          : null,
      child: Padding(
        key: const ValueKey('music-search-page-footer'),
        padding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            child: listing.pending != null || (firstPagePreview && _loading)
                ? Semantics(
                    liveRegion: true,
                    child: CircularProgressIndicator(
                        semanticsLabel: locals.musicSearchLoadingMore),
                  )
                : Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: coolingDown ? null : loadPage,
                        child: Text(
                            failure == null ? locals.loadMore : locals.retry),
                      ),
                      if ((listing.verifiedSongsOnly ||
                              firstPagePreview ||
                              listing.hasPreview) &&
                          failure != null)
                        Semantics(
                            liveRegion: true,
                            child: Text(
                                partialSongs
                                    ? locals.musicSearchSomeUnverified
                                    : _catalogError(failure, locals),
                                textAlign: TextAlign.center)),
                      if (isMusicBrowseConnectionFailure(failure))
                        const BrowseOfflineMusicButton(),
                      if (firstPagePreview && failure != null)
                        ..._searchBackupActions(listing, locals),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _collectionResults(
      BuildContext context, MusicCollection collection, MusicLayout layout) {
    final visibility = MusicVisibility.forProfile(db, db.profileId);
    return ListenableBuilder(
      listenable: visibility,
      builder: (_, __) =>
          _playlistResults(context, collection, layout, visibility),
    );
  }

  Widget _playlistResults(BuildContext context, MusicCollection collection,
      MusicLayout layout, MusicVisibility visibility) {
    final session = context.read<AppCubit>().state;
    final videos = assignPlaylistEntryIds(
        collection.tracks.map((track) => track.toVideo()));
    final reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: collection.id,
        displayTitle: collection.title,
        profileId: session.profileId);
    return MusicOfflineFilter(
      key: ValueKey((
        'music-catalog-offline-filter',
        session.profileId,
        session.sessionRevision,
        collection.id,
      )),
      videos: videos,
      builder: (context, offline) => MusicPlaylistOrderBuilder(
          reference: reference,
          builder: (context, order, sortValue) => _collectionPanes(
              context,
              collection,
              session,
              videos,
              offline,
              layout,
              visibility,
              reference,
              order,
              sortValue)),
    );
  }

  Widget _collectionPanes(
      BuildContext context,
      MusicCollection collection,
      AppState session,
      List<Video> videos,
      MusicOfflineView offline,
      MusicLayout layout,
      MusicVisibility visibility,
      PlaylistReference reference,
      MusicCollectionOrder order,
      MusicPlaylistSortValue sortValue) {
    final locals = AppLocalizations.of(context)!;
    final generation = _generation;
    final query = _playlistFindQuery.text;
    final terms = _findingPlaylist ? musicSearchTerms(query) : const <String>[];
    final allVideos = videos;
    final hidden = <String, Video>{
      for (final video in videos)
        if (visibility.isHiddenInPlaylist(reference, video.videoId))
          video.videoId: video,
    };
    MusicMixContinuation? mixContinuation() => collection.continueMix != null &&
            MusicLibraryService.forProfile(db, session.profileId)
                .contains(MusicLibraryKind.playlist, collection.id)
        ? collection.continueMix
        : null;
    final loader = _collectionLoader;
    final fixedQueue =
        collection.loadingComplete || collection.isCachedSnapshot;
    final pendingPlaylist =
        !fixedQueue && loader?.reference == reference ? loader : null;
    final onlineReady = fixedQueue || pendingPlaylist != null;
    final displayIndices = order.orderIndices(videos, sortValue: sortValue);
    final entries = offline.entries;
    final direct = !offline.enabled && hidden.isEmpty;
    final visible = direct
        ? displayIndices
        : [
            for (final index in displayIndices)
              if (!hidden.containsKey(videos[index].videoId) &&
                  (!offline.enabled || entries?[index] != null))
                index,
          ];

    // Map source occurrences, not song IDs. Only offline playback follows
    // display order, and finding songs never changes the queue.
    final queue = direct ? videos : <Video>[];
    final queuePositions = direct ? null : List<int>.filled(videos.length, -1);
    if (queuePositions != null) {
      if (offline.enabled) {
        for (final index in visible) {
          queuePositions[index] = queue.length;
          queue.add(entries![index]!);
        }
      } else {
        for (final (index, video) in videos.indexed) {
          if (hidden.containsKey(video.videoId)) continue;
          queuePositions[index] = queue.length;
          queue.add(video);
        }
      }
    }
    final firstPlayable = offline.enabled
        ? -1
        : queue.indexWhere(MusicScreen._playableCollectionEntry);
    final canPlayAll = offline.enabled
        ? collection.loadingComplete && queue.isNotEmpty
        : onlineReady && firstPlayable >= 0;
    Future<void> playOffline(int index,
        {bool shuffle = false, bool songTap = false}) async {
      bool isCurrent() => offline.isCurrent() && _sameSession(session);
      final songOnly = songTap &&
          context
                  .read<SettingsCubit?>()
                  ?.state
                  .resolveMusicSongTapQueueScope(collectionDetail: true) ==
              MusicSongTapQueueScope.songOnly;
      final tracks = songOnly ? [queue[index]] : queue;
      try {
        await MusicScreen.playCollectionTracks(context, tracks,
            queueTitle: collection.title,
            startIndex: shuffle ? null : (songOnly ? 0 : index),
            shuffle: shuffle,
            songTap: songOnly,
            collectionDetail: true,
            recommendationSources: List.filled(tracks.length, reference),
            isCurrent: isCurrent);
      } catch (_) {
        if (songTap) rethrow;
        if (context.mounted && isCurrent()) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(locals.musicPlaybackError)));
        }
      }
    }

    late final aliases = _artistAliases.artistAliases;
    late final spelling = MusicSongSearchMatcher(query);
    bool matches(int index) {
      final track = collection.tracks[index];
      final text = normalizeMusicSearchText(
          '${track.title} ${track.artists.join(' ')} ${track.albumTitle ?? ''}');
      final names = catalogArtistSearchAliases(aliases, track.artistCredits);
      return musicSearchMatchesWithArtistAliases(terms, text, names) ||
          spelling.matchesLoosely([track.title, ...track.artists, ...names]);
    }

    final matching = terms.isEmpty
        ? visible
        : [
            for (final index in visible)
              if (matches(index)) index,
          ];
    _SelectableSong selectionRow(int index) => (
          id: videos[index].queueEntryId!,
          video: offline.enabled && entries != null
              ? entries[index]!
              : videos[index],
        );
    final refreshStatus = _loading
        ? const LinearProgressIndicator()
        : _failure == null
            ? null
            : Text(locals.musicDiscoverRefreshFailed);
    final loadStatus = collection.loadingComplete
        ? refreshStatus
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_findingPlaylist) Text(locals.musicPlaylistFindPartial),
                if (_loading)
                  Text(locals.playlistLoadingMore)
                else ...[
                  if (_failure != null) Text(locals.playlistLoadFailed),
                  TextButton(
                    onPressed: _retry,
                    child:
                        Text(_failure != null ? locals.retry : locals.loadMore),
                  ),
                ],
              ],
            ),
          );
    final topChart = widget.publicPlaylist &&
        musicCharts.any((chart) => chart.playlistId == collection.id);
    final information = <Widget>[
      if (validMusicAlbumPlaylistId(collection.id) != null)
        Text(locals.musicCatalogRelease),
      if (collection.playlistAuthor case final author?)
        _artistByline(
          [locals.musicCatalogPlaylistAuthor(author.name)],
          [
            MusicArtistCredit(
              name: locals.musicCatalogPlaylistAuthor(author.name),
              id: author.id,
            ),
          ],
        )
      else if (collection.artists.isNotEmpty)
        _artistByline(
          collection.artists,
          MusicArtistCredit.fromCatalog(
            collection.artists,
            collection.artistLinks,
          ),
        ),
      if (collection.description case final description?)
        MusicCatalogDescription(title: collection.title, text: description),
      PlaylistInformation(
          playlist: Playlist(
              title: collection.title,
              playlistId: collection.id,
              author: collection.artists.join(', '),
              videoCount: collection.videoCount ?? collection.tracks.length,
              updated: collection.updated,
              videos: allVideos),
          reference: reference,
          complete: collection.loadingComplete,
          enabled: !_starting),
    ];
    final secondaryActions = <Widget>[
      if (!offline.enabled)
        MusicPlaylistResume(
            reference: reference,
            videos: queue,
            complete: collection.loadingComplete,
            enabled: onlineReady && !_starting,
            onPlay: (index, position) => _playVideos(queue,
                reference: reference,
                playlistLoader: pendingPlaylist,
                continueMix: mixContinuation(),
                startIndex: index,
                startAt: position)),
      const SizedBox(height: 8),
      if (collection.isListed != false &&
          collection.tracks.isNotEmpty &&
          isMusicPlaylistOverlapCandidate(collection.id))
        MusicPlaylistOverlapShelf(
          key: ValueKey((collection.id, collection.catalogAccount)),
          playlistId: collection.id,
          catalogAccount: collection.catalogAccount,
          onOpen: (id) => _openCollection(id, knownPublic: true),
        ),
      if (collection.isListed != false)
        MusicBookmarkButton(
            entry: MusicLibraryEntry.collection(collection, album: false)),
      if (collection.loadingComplete)
        MusicLibraryActions(
            videos: queue, compact: false, recommendationSource: reference),
      if (!offline.enabled &&
          collection.loadingComplete &&
          collection.isListed == true &&
          allVideos.isNotEmpty &&
          allVideos.length == (collection.videoCount ?? allVideos.length) &&
          hidden.isEmpty &&
          _isSavedPublicPlaylist(collection.id))
        OutlinedButton.icon(
          key: const ValueKey('music-saved-playlist-repair'),
          icon: const Icon(Icons.playlist_add_check_rounded),
          label: Text(locals.musicPlaylistRepair),
          onPressed: _loading || _starting
              ? null
              : () => showMusicPlaylistRepair(context,
                  reference: reference,
                  collection: collection,
                  songs: allVideos,
                  isCurrent: () =>
                      !_loading &&
                      !_starting &&
                      identical(collection, _collection) &&
                      _active(generation, session) &&
                      _isSavedPublicPlaylist(collection.id)),
        ),
      if (musicHomeCatalogReference(collection, db) case final homeReference?)
        MusicHomePlaylistMenu(reference: homeReference),
      MusicPlaylistRecommendationToggle(reference: reference),
    ];
    final details = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!topChart) ...[
          _artwork(collection.thumbnails),
          const SizedBox(height: 12),
        ],
        Text(collection.title, style: Theme.of(context).textTheme.titleLarge),
        if (topChart)
          Text(locals.musicTrackCount(collection.tracks.length))
        else
          ...information,
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
                key: const ValueKey('music-play-all'),
                onPressed: !canPlayAll
                    ? null
                    : offline.enabled
                        ? () => playOffline(0)
                        : () => _playVideos(queue,
                            reference: reference,
                            playlistLoader: pendingPlaylist,
                            startIndex: firstPlayable,
                            continueMix: mixContinuation()),
                icon: const Icon(Icons.play_arrow),
                label: Text(locals.musicPlayAll)),
            if (collection.tracks.isNotEmpty)
              MusicCollectionSortMenu.playlist(
                reference: reference,
                order: order,
                compact: true,
                isCurrent: () =>
                    mounted &&
                    _collection?.id == collection.id &&
                    _sameSession(session),
              ),
            if (collection.loadingComplete && visible.isNotEmpty)
              MusicPlaylistSelectionActions.wholePlaylist(
                videos: queue,
                recommendationSource: reference,
                isCurrent: () =>
                    !_starting &&
                    identical(_collection, collection) &&
                    _active(generation, session),
                onPlay: (shuffle) => offline.enabled
                    ? playOffline(0, shuffle: shuffle)
                    : _playVideos(queue,
                        reference: reference,
                        continueMix: mixContinuation(),
                        shuffleOnce: shuffle),
              ),
            musicOfflineFilterButton(context, offline,
                key: const ValueKey('music-catalog-offline-toggle'),
                onToggle: () {
              if (_songSelection.active) _closeSongSelection();
              offline.toggle();
            }),
          ],
        ),
        if (topChart)
          ExpansionTile(
            key: PageStorageKey((
              'music-catalog-chart-details',
              session.profileId,
              collection.id,
            )),
            title: Text(locals.playlistViewDetails),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            tilePadding: EdgeInsets.zero,
            children: [
              _artwork(collection.thumbnails),
              ...information,
              ...secondaryActions,
            ],
          )
        else
          ...secondaryActions,
        if (!_findingPlaylist && loadStatus != null) loadStatus,
        if (hidden.isNotEmpty)
          MusicPlaylistHiddenSongs(
              playlist: reference,
              visibility: visibility,
              songs: hidden.values.toList()),
      ]),
    );
    return MusicCollectionPanes(
      detailsKey: PageStorageKey((
        'music-catalog-collection-details',
        session.profileId,
        session.sessionRevision,
        collection.id
      )),
      details: details,
      buildTracks: (_, split) {
        final header = <Widget>[
          if (!split && !_findingPlaylist) details,
          if (matching.isEmpty && collection.loadingComplete)
            Padding(
              padding: const EdgeInsets.all(24),
              child: offline.enabled && visible.isEmpty
                  ? musicOfflineCollectionEmpty(context, offline)
                  : Text(terms.isEmpty
                      ? locals.musicEmptyCollection
                      : locals.musicNoResults),
            ),
        ];
        final tracksKey = PageStorageKey((
          'music-catalog-collection-tracks',
          session.profileId,
          session.sessionRevision,
          collection.id
        ));
        final view = ListView.builder(
          key: _findingPlaylist
              ? ValueKey(('music-playlist-find', query))
              : tracksKey,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemCount: header.length + matching.length,
          itemBuilder: (_, position) {
            if (position < header.length) return header[position];
            final index = matching[position - header.length];
            final video = videos[index];
            final queueIndex = queuePositions?[index] ?? index;
            return _song(collection.tracks, index, layout,
                selectionId: videos[index].queueEntryId!,
                preloadIndex: !offline.enabled && collection.isListed == true
                    ? position - header.length
                    : null,
                reference: reference,
                collectionDetail: true,
                playlistEntry: video,
                isPlaylistOccurrenceCurrent: () =>
                    _active(generation, session) &&
                    identical(_collection, collection) &&
                    !_songSelection.active &&
                    !visibility.isHiddenInPlaylist(reference, video.videoId),
                onPlayOnInstance: offline.enabled
                    ? null
                    : (verified, choice, expectedGeneration, current) =>
                        MusicScreen.playPlaylistEntryOnInstance(
                            context, queue, verified, choice,
                            reference: reference,
                            playlistLoader: pendingPlaylist,
                            continueMix: mixContinuation(),
                            startIndex: queueIndex,
                            expectedGeneration: expectedGeneration,
                            isCurrent: current),
                offlineSong:
                    offline.enabled && entries != null ? entries[index] : null,
                onPlay: ({bool songTap = false}) => offline.enabled
                    ? playOffline(queueIndex, songTap: songTap)
                    : _playVideos(queue,
                        reference: reference,
                        playlistLoader: pendingPlaylist,
                        continueMix: mixContinuation(),
                        startIndex: queueIndex,
                        songTap: songTap,
                        collectionDetail: true));
          },
        );
        final tracks = MusicFastScroll(
          scope: (
            session.profileId,
            collection.id,
            order,
            _findingPlaylist,
            query
          ),
          leadingItems: header.length,
          sections: musicFastScrollSectionsFor<int>(context, matching,
              sortValue: order.field == MusicCollectionSortField.source
                  ? null
                  : (index) => MusicCollectionOrder.normalizeSortValue(
                      sortValue(videos[index], order.field))),
          child: view,
        );
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_songSelection.active)
                _selectionBar(
                  rows: visible.map(selectionRow).toList(),
                  matching: matching.map(selectionRow).toList(),
                  title: collection.title,
                  reference: reference,
                  isCurrent: () =>
                      _active(generation, session) &&
                      identical(_collection, collection) &&
                      _playlistFindQuery.text == query &&
                      (!offline.enabled || offline.isCurrent()),
                ),
              if (_findingPlaylist)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: VoiceSearchField(
                    scope: (session.profileId, collection.id),
                    fieldKey: const ValueKey('music-public-playlist-query'),
                    controller: _playlistFindQuery,
                    focusNode: _playlistFindInput,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _playlistFindInput.unfocus(),
                    decoration: InputDecoration(
                      labelText: locals.musicSearchPlaylist,
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: MaterialLocalizations.of(context)
                                  .clearButtonTooltip,
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                setState(_playlistFindQuery.clear);
                                _playlistFindInput.requestFocus();
                              },
                            ),
                    ),
                  ),
                ),
              if (_findingPlaylist && loadStatus != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: loadStatus,
                ),
              Expanded(child: tracks),
            ]);
      },
    );
  }

  Future<void> _buildArtistMix(MusicArtistPage page) async {
    final session = context.read<AppCubit>().state;
    final generation = _generation;
    final route = ModalRoute.of(context);
    bool current() =>
        _active(generation, session) &&
        identical(_artistPage, page) &&
        route?.isActive != false;
    final artists = await showMusicArtistMixPicker(context, page.artist,
        isCurrent: current);
    if (!mounted || !current() || artists == null || artists.isEmpty) return;
    final locals = AppLocalizations.of(context)!;
    await MusicScreen._startMix(context,
        inPlayer: false,
        isCurrent: current,
        loadingLabel: locals.musicArtistMixLoading,
        unavailableLabel: locals.musicArtistMixUnavailable,
        play: (player, isCurrent) => player.playArtistMusicMix(artists,
            queueTitle: locals.musicArtistMixTitle,
            catalog: musicCatalogService,
            loadCandidates: (current) => musicCatalogService.getArtistMixSongs(
                artists.map((artist) => artist.id),
                isCurrent: current),
            isCurrent: isCurrent));
  }

  Future<void> _openArtistSearch(MusicArtistPage page) async {
    final listing = _artistReleases;
    if (listing == null) return;
    final app = context.read<AppCubit>();
    final session = app.state;
    final database = db;
    final artist = page.artist;
    final catalog = musicCatalogService;
    final route = ModalRoute.of(context);
    final proxy = NetworkProxy.instance.config;
    final listingFromThisConnection = identical(listing.proxy, proxy);
    bool current() =>
        _sameSession(session) &&
        route?.isActive != false &&
        identical(_artistPage, page) &&
        identical(_artistReleases, listing) &&
        identical(db, database) &&
        database.profileId == session.profileId &&
        identical(catalog, musicCatalogService) &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy);
    if (!current() || route?.isCurrent == false) return;
    setState(listing.retirePendingPages);
    _queryFocus.unfocus();
    final library = MusicLibrarySession(app);
    final albums = [...page.albums, ...page.singles];
    await MusicScreen.openDeviceCollection(
      context,
      MusicCatalogArtistSearch(
        artistId: artist.id,
        artistName: _artistName(artist),
        server: listing.server,
        isSourceCurrent: current,
        cachedSongs: [
          ..._savedArtistTracks(
              library, {artist.id, listing.requestedArtistId}),
          if (listingFromThisConnection)
            for (final song in listing.visibleUploads)
              if (song.uploaderChannelId == artist.id ||
                  song.artistCredits.any((credit) => credit.id == artist.id))
                song,
        ],
        cachedReleases: [
          for (final album in albums)
            MusicCollection(
              id: album.id,
              title: album.title,
              artists: album.artists,
              artistLinks: album.artistLinks,
              thumbnails: album.thumbnails,
            ),
          if (listingFromThisConnection) ...listing.releases.values,
        ],
        releaseContinuation:
            listingFromThisConnection ? listing.continuation : null,
        needsFirstReleasePage: !listingFromThisConnection || !listing.prepared,
        onPlay: (context, song, selectionCurrent) => MusicScreen.playResultSong(
            context, song.toVideo(),
            queueTitle: artist.name, isCurrent: selectionCurrent),
        onOpenRelease: (context, id) => MusicScreen.openDeviceCollection(
            context, MusicScreen(playlistId: id, publicPlaylist: true)),
      ),
    );
  }

  Widget _artistResults(MusicArtistPage artistPage, MusicLayout layout) {
    final locals = AppLocalizations.of(context)!;
    final session = context.read<AppCubit>().state;
    final database = db;
    final artist = artistPage.artist;
    final identity = MusicArtistIdentity.catalog(artist.id);
    final name = _artistName(artist);
    final listing = _artistReleases;
    final fromSong = listing?.fromSong == true;
    final recordingsOnly = listing?.recordingsOnly == true;
    final avatar = ChannelAvatar(
      musicArtwork: true,
      name: artist.name,
      instanceOnly: true,
      images: artist.thumbnails,
      size: 56,
    );
    final title = Text(name, style: Theme.of(context).textTheme.titleLarge);
    final details = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (fromSong)
            Row(children: [
              avatar,
              const SizedBox(width: 12),
              Expanded(child: title)
            ])
          else ...[avatar, const SizedBox(height: 12), title],
          if (name != artist.name) Text(artist.name),
          if (!recordingsOnly)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                MusicBookmarkButton(entry: MusicLibraryEntry.artist(artist)),
                if (identity.isValid)
                  IconButton(
                    key: const ValueKey('music-edit-catalog-artist-alias'),
                    tooltip: locals.musicEditArtistAlias,
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => showMusicArtistAliasEditor(
                      context,
                      library: _artistAliases,
                      identity: identity,
                      originalName: artist.name,
                      isCurrent: () =>
                          _sameSession(session) &&
                          identical(db, database) &&
                          database.profileId == session.profileId &&
                          identical(_artistPage, artistPage),
                    ),
                  ),
              ],
            ),
          if (normalizeChannelId(artistPage.artist.id) case final channelId?
              when !fromSong)
            TextButton(
              onPressed: () =>
                  context.router.push(ChannelRoute(channelId: channelId)),
              child: Text(locals.musicCatalogViewChannel),
            ),
          if (artistPage.description case final String description
              when !recordingsOnly && description.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: MusicCatalogDescription(
                title: artistPage.artist.name,
                text: description,
                linkify: true,
              ),
            ),
        ],
      ),
    );
    final releases = listing == null
        ? const <Widget>[]
        : _artistReleaseTiles(artistPage.artist.id, listing);
    final uploads = listing?.visibleUploads ?? artistPage.songs;
    void loadUploads() =>
        unawaited(_loadArtistUploads(artistPage.artist.id, listing!, session));
    final librarySession = MusicLibrarySession(context.read<AppCubit>());
    final playAll = Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: FilledButton.icon(
          key: const ValueKey('music-play-artist-songs'),
          onPressed: () => _play(uploads, queueTitle: artist.name),
          icon: const Icon(Icons.play_arrow),
          label: Text(locals.musicPlayAll),
        ),
      ),
    );
    final artistMix = Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: OutlinedButton.icon(
          onPressed: () => _buildArtistMix(artistPage),
          icon: const Icon(Icons.queue_music),
          label: Text(locals.musicBuildArtistMix),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: librarySession.library.changes,
      builder: (context, _) {
        final saved = _savedArtistTracks(librarySession, {
          artistPage.artist.id,
          if (listing != null) listing.requestedArtistId,
        });
        Object savedId(MusicTrack track) => ('artist-saved', track.videoId);
        Object uploadId(int index, MusicTrack track) =>
            ('artist-uploads', index, track.videoId);
        return MusicCollectionPanes(
          detailsKey: PageStorageKey((
            'music-catalog-artist-details',
            session.profileId,
            session.sessionRevision,
            artistPage.artist.id,
          )),
          details: Column(
            children: [
              details,
              if (uploads.isNotEmpty) playAll,
              artistMix,
              ...releases
            ],
          ),
          buildTracks: (_, split) => Column(children: [
            if (_songSelection.active)
              _selectionBar(
                rows: [
                  for (final track in saved)
                    (id: savedId(track), video: track.toVideo()),
                  for (final (index, track) in uploads.indexed)
                    (id: uploadId(index, track), video: track.toVideo()),
                ],
                title: artist.name,
                savedSongs: librarySession.library,
                isCurrent: () =>
                    _sameSession(session) && identical(_artistPage, artistPage),
              ),
            Expanded(
                child: ListView(
              key: PageStorageKey((
                'music-catalog-artist-tracks',
                session.profileId,
                session.sessionRevision,
                artistPage.artist.id,
              )),
              children: [
                if (!split) ...[details, artistMix, if (!fromSong) ...releases],
                if (saved.isNotEmpty) ...[
                  _sectionTitle(locals.musicSavedSongs),
                  for (var i = 0; i < saved.length; i++)
                    _song(
                      saved,
                      i,
                      layout,
                      selectionId: savedId(saved[i]),
                      section: 'artist-saved-',
                      queueTitle: artist.name,
                    ),
                ],
                _sectionTitle(fromSong
                    ? locals.musicSongs
                    : listing?.showsRecentUploads == true
                        ? locals.musicChannelRecentUploads
                        : locals.musicChannelUploads),
                if (uploads.isNotEmpty) ...[
                  if (!split) playAll,
                  for (var i = 0; i < uploads.length; i++)
                    _song(uploads, i, layout,
                        selectionId: uploadId(i, uploads[i]),
                        queueTitle: artist.name),
                ],
                if (listing?.uploadsLoading == true)
                  _artistSectionProgress(
                      fromSong ? locals.musicSongs : locals.musicChannelUploads)
                else if (listing != null &&
                    !listing.retired &&
                    (listing.uploadsFailed || listing.topicUploadsUnavailable))
                  _artistUploadRecovery(artist, listing, session, loadUploads)
                else if (listing != null &&
                    !listing.retired &&
                    (listing.uploadContinuation != null ||
                        listing.loadMoreUploadsPlaylist != null))
                  MusicPaginationBoundary(
                    onNearEnd: listing.uploadProgress.canLoadAutomatically &&
                            _artistUploadCooldown == null
                        ? loadUploads
                        : null,
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: TextButton(
                          key: const ValueKey('music-more-artist-uploads'),
                          onPressed: _artistUploadCooldown == null
                              ? loadUploads
                              : null,
                          child: Text(locals.loadMore),
                        ),
                      ),
                    ),
                  )
                else if (uploads.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(fromSong
                        ? locals.musicNoResults
                        : locals.musicArtistEmpty),
                  ),
                if (!split && fromSong) ...releases,
              ],
            )),
          ]),
        );
      },
    );
  }

  Widget _artistUploadRecovery(MusicArtist artist,
      _ArtistReleaseListing listing, AppState session, VoidCallback retry) {
    final locals = AppLocalizations.of(context)!;
    final failure = listing.uploadsFailure;
    final blocked = _artistUploadCooldown != null;
    final help = switch (failure) {
      InvidiousServiceError(isRateLimited: true, :final retryAfter)
          when retryAfter != null && retryAfter > Duration.zero =>
        locals
            .instanceRetryAfterHelp((retryAfter.inMilliseconds / 1000).ceil()),
      InvidiousServiceError(isRateLimited: true) =>
        locals.instanceRateLimitedHelp,
      InvidiousServiceError(isAuthenticationFailure: true) =>
        locals.instanceUnauthorizedHelp,
      _ => null,
    };
    final message = help ?? _artistUploadsError(locals, listing.server);
    final artistName = artist.name.trim();
    final query = _topicSearchQuery(artistName) ?? artistName;
    final canSearch = !blocked &&
        help == null &&
        !(failure is InvidiousServiceError && failure.isGatewayAccessFailure) &&
        !isMusicBrowseConnectionFailure(failure) &&
        (listing.fromSong ||
            listing.topicUploadsUnavailable ||
            listing.topicRecentUploads != null) &&
        query.isNotEmpty &&
        ContentLink.completeWebAddress(query) == null;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, child: Text(message)),
          Wrap(spacing: 8, children: [
            if (canSearch)
              _artistSongSearchButton(locals, query,
                  isCurrent: () => _artistListingCurrent(listing, session)),
            TextButton(
              key: const ValueKey('music-retry-artist-uploads'),
              onPressed: blocked ? null : retry,
              child: Text(locals.retry),
            ),
          ]),
        ],
      ),
    );
  }

  String _artistUploadsError(AppLocalizations locals, Server? server) {
    final name = server?.name.trim();
    return name == null || name.isEmpty
        ? locals.musicArtistSongsLoadFailedCurrent
        : locals.musicArtistSongsLoadFailed(name);
  }

  Widget _artistSongSearchButton(AppLocalizations locals, String query,
          {required bool Function() isCurrent}) =>
      TextButton.icon(
        key: const ValueKey('music-search-topic-songs'),
        icon: const Icon(Icons.search),
        label: Text(locals.musicTopicSearchSongs),
        onPressed: () {
          if (!isCurrent()) return;
          MusicScreen.openDeviceCollection(context,
              MusicScreen(initialMusicOnly: true, initialQuery: query));
        },
      );

  List<MusicTrack> _savedArtistTracks(
      MusicLibrarySession session, Set<String> artistIds) {
    if (!session.isCurrent) return const [];
    return [
      for (final entry in session.library.entries)
        if (entry.kind == MusicLibraryKind.song &&
            entry.artistCredits.any((credit) => artistIds.contains(credit.id)))
          MusicTrack(
            videoId: entry.id,
            versionOrigin: entry.versionOrigin,
            title: entry.title,
            artistCredits: entry.artistCredits,
            albumPlaylistId: entry.albumPlaylistId,
            albumTitle: entry.album,
            durationSeconds: entry.durationSeconds,
            thumbnails: entry.coverThumbnails,
            videoThumbnails: entry.displayThumbnails,
            isArtTrack: entry.isArtTrack,
            isListed: entry.isListed,
            watchSource: entry.watchSource,
          ),
    ];
  }

  Widget _artistSectionProgress(String label) => Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: SizedBox.square(
            dimension: 24,
            child: MotionLoadingIndicator(
              child: CircularProgressIndicator(semanticsLabel: label),
            ),
          ),
        ),
      );

  List<Widget> _artistReleaseTiles(
      String artistId, _ArtistReleaseListing listing) {
    final locals = AppLocalizations.of(context)!;
    final canLoad =
        !listing.retired && (listing.failed || listing.continuation != null);
    final session = context.read<AppCubit>().state;
    if (listing.releases.isEmpty && !listing.loading && !canLoad) return [];
    return [
      _sectionTitle(locals.musicArtistReleases),
      for (final release in listing.releases.values)
        ListTile(
          key: ValueKey('music-release-${release.id}'),
          leading: release.thumbnails.isEmpty
              ? const SizedBox.square(
                  dimension: 48, child: Icon(Icons.album_outlined))
              : Thumbnail(
                  musicArtwork: true,
                  width: 48,
                  height: 48,
                  instanceOnly: true,
                  images: release.thumbnails,
                  decoration:
                      BoxDecoration(borderRadius: BorderRadius.circular(6)),
                  fallback: const Icon(Icons.album_outlined),
                ),
          title: Text(release.title),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _openCollection(release.id, knownPublic: true),
        ),
      if (listing.loading)
        _artistSectionProgress(locals.musicArtistReleases)
      else if (canLoad)
        Builder(builder: (footerContext) {
          void load() => unawaited(_loadArtistReleases(
              artistId, listing, session,
              canAppend: listing.continuation == null
                  ? null
                  : MusicPaginationBoundary.guardSectionAppend(footerContext)));
          return MusicPaginationBoundary(
            onNearEnd: !listing.failed &&
                    listing.releaseProgress.canLoadAutomatically &&
                    _artistReleaseCooldown == null
                ? load
                : null,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextButton(
                  onPressed: _artistReleaseCooldown == null ? load : null,
                  child: Text(listing.failed ? locals.retry : locals.loadMore),
                ),
              ),
            ),
          );
        }),
    ];
  }

  Widget _sectionTitle(String title) => Padding(
      padding: const EdgeInsets.all(16),
      child: Text(title, style: Theme.of(context).textTheme.titleMedium));

  String _searchLabel(MusicCatalogSearchType search, AppLocalizations locals) =>
      switch (search) {
        MusicCatalogSearchType.all => locals.musicSearchAll,
        MusicCatalogSearchType.songs => locals.musicSongs,
        MusicCatalogSearchType.albums => locals.localMusicBrowseAlbums,
        MusicCatalogSearchType.artists => locals.localMusicBrowseArtists,
        MusicCatalogSearchType.playlists => locals.musicPlaylists,
      };

  String _librarySearchLabel(
          MusicLibrarySearchType search, AppLocalizations locals) =>
      switch (search) {
        MusicLibrarySearchType.songs => locals.musicSongs,
        MusicLibrarySearchType.playlists => locals.musicPlaylists,
        MusicLibrarySearchType.albums => locals.localMusicBrowseAlbums,
        MusicLibrarySearchType.artists => locals.localMusicBrowseArtists,
        MusicLibrarySearchType.genres => locals.localMusicGenres,
        MusicLibrarySearchType.lyrics => locals.musicLyrics,
      };

  Widget _librarySearchFilters(Set<MusicLibrarySearchType> categories,
      AppState session, AppLocalizations locals) {
    final colors = Theme.of(context).colorScheme;
    final all = categories.length == MusicLibrarySearchType.categories.length;
    return _searchFilterRow([
      ChoiceChip(
        label: Text(locals.musicSearchAll),
        selected: !_searchingLyrics && all,
        backgroundColor: colors.surfaceContainerHigh,
        selectedColor: colors.secondaryContainer,
        side: BorderSide.none,
        shape: const StadiumBorder(),
        showCheckmark: false,
        onSelected: (_) => unawaited(_selectLibraryCategory(session, null)),
      ),
      for (final type in MusicLibrarySearchType.categories)
        FilterChip(
          label: Text(_librarySearchLabel(type, locals)),
          selected: !_searchingLyrics && !all && categories.contains(type),
          backgroundColor: colors.surfaceContainerHigh,
          selectedColor: colors.secondaryContainer,
          side: BorderSide.none,
          shape: const StadiumBorder(),
          showCheckmark: true,
          onSelected: (_) => unawaited(_selectLibraryCategory(session, type)),
        ),
      ChoiceChip(
        label: Text(locals.musicLyrics),
        selected: _searchingLyrics,
        backgroundColor: colors.surfaceContainerHigh,
        selectedColor: colors.secondaryContainer,
        side: BorderSide.none,
        shape: const StadiumBorder(),
        showCheckmark: false,
        onSelected: (_) => _toggleLibraryLyrics(session),
      ),
    ]);
  }

  Widget _searchFilters<T>(
    List<T> types, {
    required T selected,
    required String Function(T) label,
    required ValueChanged<T> select,
  }) {
    final colors = Theme.of(context).colorScheme;
    return _searchFilterRow([
      for (final type in types)
        ChoiceChip(
          label: Text(label(type)),
          selected: selected == type,
          backgroundColor: colors.surfaceContainerHigh,
          selectedColor: colors.secondaryContainer,
          side: BorderSide.none,
          shape: const StadiumBorder(),
          showCheckmark: false,
          onSelected: (_) => select(type),
        ),
    ]);
  }

  Widget _searchFilterRow(List<Widget> chips) {
    return SingleChildScrollView(
      key: const ValueKey('music-search-filters'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        for (final chip in chips)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: chip,
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => MusicScreenPrivacySurface(
        active: !widget.embedded,
        child: _buildMusicScreen(context),
      );

  Widget _buildMusicScreen(BuildContext context) {
    // A newer page can cover a launcher during lookup. Wait until that page
    // leaves before dismissing the abandoned launcher, so its Back destination
    // is the original browsing screen and its own navigation stays intact.
    if (widget.videoId != null && widget.playlistId == null) {
      final route = ModalRoute.of(context);
      if (route != null && route.isActive && !route.isFirst) {
        final launch = widget.songLaunch;
        if (!route.isCurrent &&
            _loading &&
            (_resolvedSong == null || launch != null) &&
            launch?._accepted != true &&
            launch?._returningToSource != true) {
          _abandonedSongRequest = _generation;
          final abandon = launch?._onAbandon;
          if (abandon != null) {
            launch!._onAbandon = null;
            WidgetsBinding.instance.addPostFrameCallback((_) => abandon());
          }
        } else if (route.isCurrent && _abandonedSongRequest == _generation) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _abandonedSongRequest == _generation &&
                route.isCurrent &&
                !route.isFirst) {
              _abandonedSongRequest = null;
              route.navigator!.pop();
            }
          });
        }
      }
    }
    return MultiBlocListener(
      listeners: [
        BlocListener<AppCubit, AppState>(
          listenWhen: (before, after) =>
              before.profileId != after.profileId ||
              before.sessionRevision != after.sessionRevision ||
              before.server != after.server ||
              (!before.globalLoading && after.globalLoading) ||
              (!before.sessionRecoveryRequired &&
                  after.sessionRecoveryRequired),
          listener: (context, state) => _clearForSession(),
        ),
        if (context.read<SettingsCubit?>() != null)
          BlocListener<SettingsCubit, SettingsState>(
            listener: (context, state) {
              if (state.distractionFreeMode) _clearOnlineSuggestions();
              if (_onlineListing?.country != _searchCountry) {
                _retireOnlineSearch();
              }
            },
          ),
      ],
      child: switch (_tvSong) {
        final song? => song,
        null when widget.videoId != null && widget.playlistId == null =>
          _openingPlayer(context),
        null => PlayerModalBackHandler(
            active: _songSelection.active && TickerMode.of(context),
            priority: 6,
            onBack: _closeSongSelection,
            child: _browser(context),
          ),
      },
    );
  }

  Widget _openingPlayer(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final song = _resolvedSong;
    final retry = _retry;
    final routeCanPop = ModalRoute.of(context)?.canPop == true;
    void back() => Navigator.of(context).maybePop();
    final Widget body;
    if (_loading) {
      final requested = widget.startIndex >= 0
          ? widget.queue.elementAtOrNull(widget.startIndex)
          : null;
      if (!_retryingSong) {
        return MusicPlayerOpening.loading(
          entry: song ?? requested,
          onBack: routeCanPop ? back : null,
        );
      }
      body = const VideoRetryNotice();
    } else if (_failure != null && retry != null) {
      body = _MusicPlaybackFailure(
          onRetry: retry,
          offerInstanceSettings: isOnlineMusicPlaybackEntry(song),
          failure: RecordingPlaybackFailure(
              error: _failure!,
              instance: _linkedSongAttempt,
              stage: _linkedSongStage));
    } else if (song != null) {
      // The expanded player normally owns the screen by now. An interrupted
      // queue admission can be tried again without leaving the song.
      body = Column(mainAxisSize: MainAxisSize.min, children: [
        Text(song.musicMetadata!.title, textAlign: TextAlign.center),
        if (song.musicMetadata!.artist.isNotEmpty)
          Text(
            _artistAliases.catalogArtistByline(
                song.musicMetadata!.artist, song.musicMetadata!.artistCredits),
            textAlign: TextAlign.center,
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
            autofocus: isTv,
            onPressed: () {
              final player = context.read<PlayerCubit>();
              if (!player.state.isHidden &&
                  player.state.isAudio &&
                  player.state.currentlyPlaying?.videoId == song.videoId) {
                player.showBigPlayer();
              } else {
                retry?.call();
              }
            },
            icon: const Icon(Icons.play_arrow),
            label: Text(locals.musicPlay)),
      ]);
    } else {
      body = Text(locals.musicPlaybackError, textAlign: TextAlign.center);
    }
    return MusicPlayerOpening(
      onBack: routeCanPop ? back : null,
      child: !isTv && widget.songLaunch == null && song != null
          ? ValueListenableBuilder(
              valueListenable:
                  context.read<PlayerCubit>().musicSelectionFeedback,
              builder: (context, selection, child) {
                if (selection?.failed == true &&
                    identical(selection!.occurrence.source, this) &&
                    selection.occurrence.id == playbackQueueId(song)) {
                  return const MusicSelectionNotice();
                }
                return child!;
              },
              child: body,
            )
          : body,
    );
  }

  Widget _browseUp(BuildContext context, AppLocalizations locals) {
    if (_songSelection.active || _findingPlaylist) {
      return IconButton(
        key: const ValueKey('music-browser-up'),
        tooltip: MaterialLocalizations.of(context).backButtonTooltip,
        icon: const BackButtonIcon(),
        onPressed:
            _songSelection.active ? _closeSongSelection : _closePlaylistFind,
      );
    }
    final route = ModalRoute.of(context);
    final session = context.read<AppCubit>().state;
    final generation = _generation;
    final upLabel = _browseHistory.isEmpty && !_returnToOrigin
        ? locals.musicBackToSearch
        : MaterialLocalizations.of(context).backButtonTooltip;
    final rootLabel = _canReturnToBrowseCaller(route)
        ? locals.musicReturnToPreviousScreen
        : _searched
            ? locals.musicReturnToSearchResults
            : locals.musicBackToSearch;
    void returnToRoot() =>
        unawaited(_returnToBrowseRoot(route, session, generation));
    return MergeSemantics(
      child: Semantics(
        customSemanticsActions: {
          CustomSemanticsAction(label: rootLabel): returnToRoot,
        },
        child: GestureDetector(
          excludeFromSemantics: true,
          onLongPress: returnToRoot,
          child: Tooltip(
            message: upLabel,
            triggerMode: TooltipTriggerMode.manual,
            child: IconButton(
              key: const ValueKey('music-browser-up'),
              onPressed: () {
                if (_returnToOrigin) {
                  Navigator.of(context).maybePop();
                } else {
                  _backToSearch();
                }
              },
              icon: const Icon(Icons.arrow_back),
            ),
          ),
        ),
      ),
    );
  }

  Widget _browser(BuildContext context) {
    final session = context.read<AppCubit>().state;
    final locals = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final librarySession =
        _searchingLibrary ? context.watch<AppCubit>().state : null;
    final libraryCategories = (librarySession == null
            ? null
            : _libraryPreferences(librarySession)?.categories) ??
        MusicLibrarySearchType.categories;
    final canDismissDraft =
        _onlineSuggestions?.isCurrent() == true || _canRestoreListedQuery;
    final searchOutline = OutlineInputBorder(
        borderRadius: BorderRadius.circular(32), borderSide: BorderSide.none);
    return PopScope(
      canPop: !TickerMode.of(context) ||
          (!_songSelection.active &&
              !_findingPlaylist &&
              !canDismissDraft &&
              _shortcutBack == null &&
              (!_hasBrowsePage || _returnToOrigin || _returningToOrigin)),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _returningToOrigin || !TickerMode.of(context)) return;
        if (_songSelection.active) {
          _closeSongSelection();
        } else if (_findingPlaylist) {
          _closePlaylistFind();
        } else if (canDismissDraft) {
          _dismissOnlineSuggestions();
        } else if (_hasBrowsePage && !_returnToOrigin) {
          _backToSearch();
        } else {
          _shortcutBack?.call();
        }
      },
      child: Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
        },
        child: Scaffold(
          appBar: widget.embedded && !_hasBrowsePage
              ? null
              : AppBar(
                  title: widget.embedded ? null : Text(locals.music),
                  leading: _hasBrowsePage ? _browseUp(context, locals) : null,
                  actions: [
                    if (widget.embedded && TickerMode.of(context))
                      const MusicSettingsButton(),
                    if (_collection case final collection?
                        when collection.loadingComplete &&
                            _isSavedPublicPlaylist(collection.id))
                      IconButton(
                        key: const ValueKey('music-saved-playlist-refresh'),
                        tooltip: locals.refresh,
                        onPressed: _loading ? null : _retry,
                        icon: const Icon(Icons.refresh),
                      ),
                    if (_collection != null && !_findingPlaylist)
                      IconButton(
                        key: const ValueKey('music-public-playlist-find'),
                        focusNode: _playlistFindButton,
                        tooltip: locals.musicSearchPlaylist,
                        onPressed: _openPlaylistFind,
                        icon: const Icon(Icons.search),
                      ),
                    if (_artistPage case final artistPage?) ...[
                      IconButton(
                        key: const ValueKey('music-catalog-artist-search'),
                        tooltip: locals.musicSearchArtistCatalog,
                        onPressed: () => _openArtistSearch(artistPage),
                        icon: const Icon(Icons.search),
                      ),
                      if (_artistReleases?.recordingsOnly != true)
                        MusicArtistLinkActions(
                          artistId: artistPage.artist.id,
                          session: session,
                          isCurrent: () =>
                              identical(_artistPage, artistPage) &&
                              _sameSession(session),
                        ),
                    ],
                  ],
                ),
          body: SafeArea(
            child: Padding(
              padding: isTv
                  ? EdgeInsets.symmetric(
                      horizontal: TvOverscan.horizontal,
                      vertical: TvOverscan.vertical)
                  : EdgeInsets.zero,
              child: LayoutBuilder(builder: (context, constraints) {
                final layout = context.select((SettingsCubit? cubit) =>
                    cubit?.state.musicLayout ?? const MusicLayout.defaults());
                if (_findingPlaylist || _artistReleases?.fromSong == true) {
                  return _results(layout, libraryCategories);
                }
                final showEmbeddedActions = widget.embedded &&
                    !_hasBrowsePage &&
                    !isTv &&
                    TickerMode.of(context);
                final submit = IconButton(
                  autofocus: isTv,
                  tooltip: locals.search,
                  onPressed: _submitActiveSearch,
                  icon: const Icon(Icons.search),
                );
                final searchField = _withOnlineRecents(VoiceSearchField(
                  fieldKey: const ValueKey('music-search'),
                  microphoneKey: const ValueKey('music-voice-search'),
                  mode: _searchingLibrary
                      ? VoiceSearchMode.filter
                      : VoiceSearchMode.online,
                  scope: (
                    _generation,
                    _searchIntentRevision,
                    _libraryResultRevision
                  ),
                  onVoiceInput:
                      _searchingLibrary ? null : _fillOnlineVoiceDraft,
                  controller: _search,
                  focusNode: _queryFocus,
                  enableIMEPersonalizedLearning: !_searchingLibrary,
                  textInputAction: TextInputAction.search,
                  onChanged: _searchInputChanged,
                  onSubmitted: (_) => _submitActiveSearch(),
                  decoration: InputDecoration(
                      hintText: _searchingLyrics
                          ? locals.musicSearchLyricsHint
                          : _searchingLibrary
                              ? locals.musicSearchLibraryHint
                              : locals.musicInvidiousSearchHint,
                      filled: true,
                      fillColor: colors.surfaceContainerHigh,
                      border: searchOutline,
                      focusedBorder: searchOutline.copyWith(
                          borderSide: BorderSide(color: colors.primary)),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 14),
                      suffixIcon: _searchingLibrary
                          ? ValueListenableBuilder<String>(
                              valueListenable: _libraryQuery,
                              builder: (context, query, _) => query.isEmpty
                                  ? submit
                                  : IconButton(
                                      key: const ValueKey(
                                          'music-library-search-clear'),
                                      tooltip: MaterialLocalizations.of(context)
                                          .clearButtonTooltip,
                                      icon: const Icon(Icons.clear),
                                      onPressed: () {
                                        _librarySearch.clear();
                                        _searchInputChanged('');
                                        _queryFocus.requestFocus();
                                      },
                                    ),
                            )
                          : submit),
                ));
                Widget controls =
                    Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: showEmbeddedActions
                        ? Row(children: [
                            if (_searchingLibrary && _shortcutBack != null)
                              BackButton(
                                  key: const ValueKey(
                                      'music-library-search-back'),
                                  onPressed: _shortcutBack)
                            else if (ModalRoute.of(context)
                                    ?.impliesAppBarDismissal ==
                                true)
                              const BackButton(),
                            Expanded(child: searchField),
                            const MusicSettingsButton(),
                          ])
                        : searchField,
                  ),
                  if (_canSwitchSearchSource &&
                      !_hasBrowsePage &&
                      !(_browseRequest && _loading))
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                        child: SegmentedButton<MusicSearchSource>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: MusicSearchSource.online,
                              label: Text(locals.musicSearchOnlineSource,
                                  key: const ValueKey(
                                      'music-search-source-online')),
                            ),
                            ButtonSegment(
                              value: MusicSearchSource.library,
                              label: Text(locals.musicLibrary,
                                  key: const ValueKey(
                                      'music-search-source-library')),
                            ),
                          ],
                          selected: {_searchSource},
                          onSelectionChanged: (sources) =>
                              _selectSearchSource(sources.single),
                        ),
                      ),
                    ),
                  if (isTv)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: _resumeAction()),
                    )
                  else
                    _resumeAction(),
                  if (!_hasBrowsePage)
                    if (_searchingLibrary)
                      _librarySearchFilters(
                          libraryCategories, librarySession!, locals)
                    else
                      _searchFilters(
                        [
                          MusicCatalogSearchType.songs,
                          if (_canSwitchSearchSource ||
                              widget.initialSearchType ==
                                  MusicCatalogSearchType.all)
                            MusicCatalogSearchType.all,
                          MusicCatalogSearchType.albums,
                          MusicCatalogSearchType.artists,
                          MusicCatalogSearchType.playlists,
                        ],
                        selected: _type,
                        label: (type) => _searchLabel(type, locals),
                        select: _selectOnlineType,
                      ),
                  if ((_canSwitchSearchSource || widget.initialMusicOnly) &&
                      !_searchingLibrary &&
                      !_hasBrowsePage &&
                      _type == MusicCatalogSearchType.songs)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            FilterChip(
                              label: Text(locals.musicSearchMusicOnly),
                              selected: _musicOnlySearch,
                              onSelected: _selectMusicOnly,
                            ),
                            Text(locals.musicSearchInvidiousSource,
                                style: Theme.of(context).textTheme.bodySmall),
                            if (!widget.embedded &&
                                widget.initialMusicOnly &&
                                _musicOnlySearch &&
                                _onlineListing?.query == widget.initialQuery &&
                                _onlineSearch.text.trim() ==
                                    widget.initialQuery)
                              TextButton(
                                onPressed: () => _selectMusicOnly(false),
                                child:
                                    Text(locals.musicSearchAllVideosForArtist),
                              ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                ]);
                if (isTv ||
                    (widget.embedded && getDeviceType() == DeviceType.phone)) {
                  // Reserve room for results whenever the query controls fit.
                  // In a short viewport the remaining controls can scroll.
                  final minimumQueryHeight =
                      MediaQuery.textScalerOf(context).scale(16) + 52;
                  final resultsSpace =
                      (constraints.maxHeight - minimumQueryHeight)
                          .clamp(0.0, 64.0);
                  controls = ConstrainedBox(
                    constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight - resultsSpace),
                    child: SingleChildScrollView(child: controls),
                  );
                }
                return Column(children: [
                  controls,
                  Expanded(child: _results(layout, libraryCategories))
                ]);
              }),
            ),
          ),
        ),
      ),
    );
  }
}

bool _samePlayingSourceSession(AppState current, AppState original) =>
    !current.globalLoading &&
    !current.sessionRecoveryRequired &&
    current.profileId == db.profileId &&
    current.profileId == original.profileId &&
    current.sessionRevision == original.sessionRevision &&
    current.server == original.server;

/// The source route shares the player that opened it, including on TV.
class _PlayingMusicSourceRoute extends MaterialPageRoute<void>
    implements MusicSelectionPlayerRoute {
  _PlayingMusicSourceRoute(Widget page, PlayerCubit player, AppCubit app,
      AppState session, SettingsCubit? settings)
      : super(builder: (_) {
          return MultiBlocProvider(
            providers: [
              BlocProvider.value(value: player),
              BlocProvider.value(value: app),
              if (settings != null) BlocProvider.value(value: settings),
            ],
            child: BlocBuilder<AppCubit, AppState>(builder: (context, state) {
              final sameSession = _samePlayingSourceSession(state, session);
              return ValueListenableBuilder(
                valueListenable: player.musicSelectionFeedback,
                builder: (context, selection, _) {
                  final opening = sameSession &&
                          identical(
                              selection?.openingRoute, ModalRoute.of(context))
                      ? selection
                      : null;
                  final entry = opening == null
                      ? null
                      : context.select((PlayerCubit player) =>
                          player.selectedMusicOpeningEntry);
                  return PlayerModalBackHandler(
                    priority: 5,
                    onBack: opening != null
                        ? () =>
                            player.dismissMusicOpeningPlayer(minimize: false)
                        : () => unawaited(Navigator.of(context).maybePop()),
                    child: Stack(fit: StackFit.expand, children: [
                      Offstage(
                        offstage: opening != null,
                        child: ExcludeFocus(
                          excluding: opening != null,
                          child: sameSession
                              ? page
                              : Scaffold(
                                  appBar: AppBar(),
                                  body: Center(
                                      child: Text(AppLocalizations.of(context)!
                                          .musicSourceUnavailable))),
                        ),
                      ),
                      if (opening != null)
                        MusicPlayerOpening.loading(
                          entry: entry ?? opening.occurrence.entry,
                          title: opening.occurrence.title,
                          onBack: () =>
                              player.dismissMusicOpeningPlayer(minimize: false),
                        ),
                    ]),
                  );
                },
              );
            }),
          );
        });
}

/// TV Now Playing presents the engine's selected song or initializes a separate
/// player for other destinations such as restoring a suspended session.
class _MusicTvPlayer extends StatelessWidget {
  final List<Video> videos;
  final String? queueTitle;
  final ({
    String title,
    int? startIndex,
    bool Function() isCurrent,
    List<PlaylistReference?>? recommendationSources,
  })? collectionQueue;
  final List<LocalMusicTrack>? localTracks;
  final List<OnDeviceMusicEntry>? onDeviceTracks;
  final bool Function()? onDeviceMusicIsCurrent;
  final bool retainOnDeviceQueueOrder;
  final bool resumeSession;
  final Future<bool> Function(PlayerCubit)? resumeSuspended;
  final PlaylistReference? reference;
  final PlaylistLoadSession? playlistLoader;
  final MusicMixContinuation? continueMix;
  final PlaylistReference? recommendationSource;
  final MusicCardOrigin? cardOrigin;
  final int startIndex;
  final Duration startAt;
  final bool shuffleOnce;
  final bool songTap;
  final bool collectionDetail;
  final bool resultSong;
  final bool Function()? resultSongIsCurrent;
  final Server? playbackInstance;
  final bool songRadio;
  final Future<bool?> Function(PlayerCubit)? startMix;

  const _MusicTvPlayer(
      {required this.videos,
      this.queueTitle,
      this.collectionQueue,
      this.localTracks,
      this.onDeviceTracks,
      this.onDeviceMusicIsCurrent,
      this.retainOnDeviceQueueOrder = false,
      this.resumeSession = false,
      this.resumeSuspended,
      this.reference,
      this.playlistLoader,
      this.continueMix,
      this.cardOrigin,
      this.recommendationSource,
      this.startIndex = 0,
      this.startAt = Duration.zero,
      this.shuffleOnce = false,
      this.songTap = false,
      this.collectionDetail = false,
      this.resultSong = false,
      this.resultSongIsCurrent,
      this.playbackInstance,
      this.songRadio = false,
      this.startMix});

  @override
  Widget build(BuildContext context) =>
      MusicScreenPrivacySurface(child: _buildPlayer(context));

  Widget presentation(PlayerCubit owner) => MusicScreenPrivacySurface(
      child:
          Builder(builder: (context) => _buildPlayer(context, owner: owner)));

  Future<void> startSelection(PlayerCubit player) {
    if (resultSong) return playResult(player);
    if (localTracks case final tracks?) {
      return player.playLocalMusic(tracks,
          startIndex: startIndex,
          queueTitle: queueTitle,
          songTap: songTap,
          collectionDetail: collectionDetail);
    }
    if (onDeviceTracks case final tracks?) {
      return player.playOnDeviceMusic(tracks,
          startIndex: startIndex,
          queueTitle: queueTitle,
          retainQueueOrder: retainOnDeviceQueueOrder,
          isCurrent: onDeviceMusicIsCurrent,
          songTap: songTap);
    }
    if (collectionQueue case final collection?) {
      return player.playMusicCollectionQueue(videos,
          queueTitle: collection.title,
          startIndex: collection.startIndex,
          isCurrent: collection.isCurrent,
          recommendationSources: collection.recommendationSources,
          songTap: songTap,
          collectionDetail: collectionDetail);
    }
    if (reference case final playlist?) {
      return player.playPlaylist(videos,
          fromMusic: true,
          reference: playlist,
          playlistLoader: playlistLoader,
          continueMix: continueMix,
          audio: true,
          startIndex: startIndex,
          startAt: startAt,
          shuffleOnce: shuffleOnce,
          songTap: songTap,
          collectionDetail: collectionDetail);
    }
    if (cardOrigin case final origin?) {
      return player.playMusicFromCard(videos,
          origin: origin,
          queueTitle: queueTitle,
          recommendationSource: recommendationSource,
          startIndex: startIndex,
          startAt: startAt,
          songTap: songTap,
          collectionDetail: collectionDetail);
    }
    return player.playVideo(videos,
        fromMusic: true,
        audio: true,
        queueTitle: queueTitle,
        recommendationSource: recommendationSource,
        startIndex: startIndex,
        startAt: startAt,
        songTap: songTap,
        collectionDetail: collectionDetail);
  }

  Future<void> playResult(PlayerCubit player) async {
    if (playbackInstance case final choice?) {
      player.setEvent(const MediaEvent(state: MediaState.loading));
      try {
        final generation = player.playbackInstanceChoiceGeneration;
        if (reference case final playlist?) {
          await player.playPlaylistOnInstance(videos, choice,
              reference: playlist,
              playlistLoader: playlistLoader,
              continueMix: continueMix,
              startIndex: startIndex,
              expectedGeneration: generation,
              audio: true,
              startAt: startAt,
              isCurrent: resultSongIsCurrent);
        } else {
          await player.playVideoOnInstance(videos.single, choice,
              expectedGeneration: generation,
              audio: true,
              isCurrent: resultSongIsCurrent);
        }
      } catch (_) {
        // The route owns this attempt and keeps its retry on the chosen account.
      }
      if (!player.isClosed &&
          !player.state.isClosing &&
          !player.state.hasVideo) {
        player.setEvent(const MediaEvent(state: MediaState.error));
      }
      return;
    }
    if (songRadio) {
      return player.playMusicSongRadio(videos.single,
          queueTitle: queueTitle!, isCurrent: resultSongIsCurrent);
    }
    return onDeviceTracks != null
        ? player.playOnDeviceResultSong(onDeviceTracks!.single,
            queueTitle: queueTitle, isCurrent: onDeviceMusicIsCurrent)
        : player.playMusicResultSong(videos.single,
            queueTitle: queueTitle,
            cardOrigin: cardOrigin,
            startAt: startAt,
            isCurrent: resultSongIsCurrent);
  }

  Widget _buildPlayer(BuildContext context, {PlayerCubit? owner}) {
    final suspended = resumeSuspended;
    Future<void> playSuspended(PlayerCubit player) async {
      player.setEvent(const MediaEvent(state: MediaState.loading));
      if (!await suspended!(player) && !player.isClosed) {
        player.setEvent(const MediaEvent(state: MediaState.error));
      }
    }

    // Startup and retry must assign a tapped occurrence from the same source.
    final initial = PlayerState.init(resumeSession || songTap ? null : videos);
    PlayerCubit createPlayer(BuildContext context) => PlayerCubit(
        initial.copyWith(
            videos: songTap && !resumeSession ? videos : initial.videos,
            isAudio: true,
            isMini: false,
            isHidden: false,
            startAt: startAt),
        context.read<SettingsCubit>(),
        resume: resumeSession,
        fromMusic: true,
        initialSongTap: songTap,
        initialCollectionDetail: collectionDetail,
        initialLocalMusic: localTracks,
        initialOnDeviceMusic: onDeviceTracks,
        initialOnDeviceMusicIsCurrent: onDeviceMusicIsCurrent,
        retainInitialOnDeviceQueueOrder: retainOnDeviceQueueOrder,
        initialQueueTitle: queueTitle,
        initialMusicCollection: collectionQueue,
        initialMusicMix: startMix,
        initialMusicResult: suspended != null
            // The restore waits for the TV player to finish initializing.
            ? (player) async => unawaited(playSuspended(player))
            : resultSong
                ? playResult
                : null,
        playlistReference: reference,
        playlistLoader: playlistLoader,
        continueMix: continueMix,
        initialRecommendationSource: recommendationSource,
        initialMusicCardOrigin: cardOrigin,
        startIndex: startIndex,
        playlistShuffleOnce: shuffleOnce,
        playlistAudio: true);
    final controls = _TvMusicSelectionScope(
        child: Shortcuts(
      shortcuts: {
        LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
      },
      child: Scaffold(
        appBar: AppBar(title: Text(AppLocalizations.of(context)!.music)),
        body: SafeArea(
          child: BlocBuilder<PlayerCubit, PlayerState>(
            builder: (context, state) {
              final player = context.read<PlayerCubit>();
              if (suspended != null && !state.hasVideo) {
                if (state.mediaEvent.state == MediaState.error) {
                  return _MusicPlaybackFailure(
                      onRetry: () => playSuspended(player));
                }
                return const Center(child: CircularProgressIndicator());
              }
              final mix = startMix;
              if (mix != null && state.currentlyPlaying == null) {
                if (state.mediaEvent.state == MediaState.error) {
                  return _MusicPlaybackFailure(
                      onRetry: () => player.startInitialMusicMix(mix));
                }
                return const Center(child: CircularProgressIndicator());
              }
              final tracks = localTracks;
              final onDevice = onDeviceTracks;
              final requested =
                  startIndex >= 0 ? videos.elementAtOrNull(startIndex) : null;
              final requestedTitle = songTap && startIndex >= 0
                  ? tracks?.elementAtOrNull(startIndex)?.title ??
                      onDevice?.elementAtOrNull(startIndex)?.title ??
                      requested?.musicMetadata?.title ??
                      requested?.title
                  : null;
              final loading = MusicPlayerOpening.loading(
                  entry: requested, title: requestedTitle, showHeader: false);
              if (resultSong &&
                  !state.hasVideo &&
                  (state.isClosing ||
                      state.mediaEvent.state == MediaState.error ||
                      (onDevice == null && state.videos.isEmpty))) {
                return MusicSelectionNotice(
                    autofocus: true,
                    failuresOnly: true,
                    fallback: state.isClosing ||
                            state.mediaEvent.state == MediaState.error
                        ? _MusicPlaybackFailure(
                            reason: player.playbackFailureReason,
                            failure: player.recordingPlaybackFailure,
                            offerInstanceSettings:
                                isOnlineMusicPlaybackEntry(requested),
                            showBackup: playbackInstance == null &&
                                player.playbackFailureReason ==
                                    PlaybackFailureReason
                                        .temporaryStreamFailure &&
                                PlayerCubit.supportsPlaybackBackup(
                                    videos.firstOrNull),
                            onRetry: () => playResult(player))
                        : loading);
              }
              if (collectionQueue case final collection?) {
                context.watch<AppCubit>();
                if (!collection.isCurrent()) {
                  return Center(
                      child: Text(AppLocalizations.of(context)!
                          .musicSourceUnavailable));
                }
                if (state.isClosing ||
                    state.videos.isEmpty ||
                    (state.currentlyPlaying == null &&
                        state.mediaEvent.state == MediaState.error)) {
                  return _MusicPlaybackFailure(
                      offerInstanceSettings: isOnlineMusicPlaybackEntry(
                          videos.elementAtOrNull(collection.startIndex ?? 0)),
                      showBackup: player.playbackFailureReason ==
                              PlaybackFailureReason.temporaryStreamFailure &&
                          PlayerCubit.supportsPlaybackBackup(videos
                              .elementAtOrNull(collection.startIndex ?? 0)),
                      onRetry: () => player.playMusicCollectionQueue(videos,
                          queueTitle: collection.title,
                          startIndex: collection.startIndex ?? 0,
                          songTap: songTap,
                          collectionDetail: collectionDetail,
                          isCurrent: collection.isCurrent,
                          recommendationSources:
                              collection.recommendationSources));
                }
              }
              final saved =
                  resumeSession && !state.hasVideo ? player.savedSession : null;
              final localResume = saved != null &&
                  (saved.currentDeviceId != null ||
                      saved.offlineFingerprints.containsKey(saved.currentId));
              if (!state.hasVideo &&
                  (tracks != null || onDevice != null || localResume)) {
                if (state.isClosing ||
                    state.mediaEvent.state == MediaState.error) {
                  return _MusicPlaybackFailure(
                      onRetry: onDevice != null
                          ? () => player.playOnDeviceMusic(onDevice,
                              startIndex: startIndex,
                              queueTitle: queueTitle,
                              songTap: songTap,
                              retainQueueOrder: retainOnDeviceQueueOrder,
                              isCurrent: onDeviceMusicIsCurrent)
                          : tracks == null
                              ? player.resumeSession
                              : () => player.playLocalMusic(tracks,
                                  startIndex: startIndex,
                                  queueTitle: queueTitle,
                                  songTap: songTap,
                                  collectionDetail: collectionDetail));
                }
                return loading;
              }
              if (state.isClosing ||
                  (state.videos.isEmpty && state.offlineVideos.isEmpty)) {
                return _MusicPlaybackFailure(
                    offerInstanceSettings:
                        isOnlineMusicPlaybackEntry(requested),
                    showBackup: player.playbackFailureReason ==
                            PlaybackFailureReason.temporaryStreamFailure &&
                        PlayerCubit.supportsPlaybackBackup(
                            videos.elementAtOrNull(startIndex)),
                    onRetry: mix != null
                        ? () => player.startInitialMusicMix(mix)
                        : resumeSession
                            ? player.resumeSession
                            : () => startSelection(player));
              }
              if (!state.hasVideo) {
                return MusicSelectionNotice(
                  autofocus: true,
                  failuresOnly: true,
                  fallback: PlayerRetryIndicator.visibleFor(state)
                      ? const Center(child: PlayerRetryIndicator())
                      : loading,
                );
              }
              return Stack(
                fit: StackFit.passthrough,
                children: [
                  _MusicTvAudio(
                      video: state.currentlyPlaying,
                      offlineVideo: state.offlineCurrentlyPlaying),
                  const Positioned.fill(child: PlayerRetryIndicator()),
                ],
              );
            },
          ),
        ),
      ),
    ));
    return owner == null
        ? BlocProvider(create: createPlayer, child: controls)
        : BlocProvider.value(value: owner, child: controls);
  }
}

class _TvMusicSelectionScope extends StatelessWidget {
  const _TvMusicSelectionScope({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    return MusicSelectionFeedback(
      child: PopScope<void>(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop && !player.ownsAudioDecoder) {
            player.cancelPendingMusicSelection();
          }
        },
        child: child,
      ),
    );
  }
}

class _MusicPlaybackFailure extends StatelessWidget {
  final VoidCallback onRetry;
  final PlaybackFailureReason? reason;
  final bool showBackup;
  final bool offerInstanceSettings;
  final RecordingPlaybackFailure? failure;

  const _MusicPlaybackFailure(
      {required this.onRetry,
      this.reason,
      this.showBackup = false,
      this.offerInstanceSettings = false,
      this.failure});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final player = context.watch<PlayerCubit?>();
    return Center(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              playbackFailureText(locals, reason,
                  failure: failure, music: true),
              textAlign: TextAlign.center),
          const SizedBox(height: 12),
          FilledButton.icon(
              autofocus: true,
              onFocusChange: revealFocusedRetry,
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: Text(locals.retry)),
          if (player != null && player.canChangePlaybackInstance)
            TextButton.icon(
                key: const ValueKey('player-instance-error-open'),
                onPressed: () =>
                    showPlayerInstancePicker(context, player: player),
                icon: const Icon(Icons.language),
                label: Text(failure?.offersNadekoInstanceChoice == true
                    ? locals.chooseInstance
                    : locals.switchPlaybackInstance))
          else if (offerInstanceSettings && !showBackup)
            const MusicInstanceSettingsButton(),
          if (reason == PlaybackFailureReason.chooseMusicUpload)
            MusicAlternateUploadButton(player: context.read<PlayerCubit>()),
          if (failure case final details?) ...recordingFailureActions(details),
          if (showBackup) const MusicPlaybackBackupButton(),
        ]),
      ),
    );
  }
}

/// A player surface for Android Files opens from TV or the setup screen.
class OpenedAudioPlaybackPage extends StatelessWidget {
  final bool television;

  const OpenedAudioPlaybackPage({super.key, required this.television});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(AppLocalizations.of(context)!.music)),
        body: SafeArea(
          child: BlocBuilder<PlayerCubit, PlayerState>(
            builder: (context, state) {
              final file = state.offlineCurrentlyPlaying;
              if (file != null) {
                return _MusicTvAudio(
                    offlineVideo: file, television: television);
              }
              if (state.mediaEvent.state == MediaState.error) {
                return Center(
                    child: Text(
                        AppLocalizations.of(context)!.musicSourceUnavailable));
              }
              return const Center(child: CircularProgressIndicator());
            },
          ),
        ),
      );
}

/// Keep the decoder mounted while Music and its queue change presentation.
class _MusicTvAudio extends StatelessWidget {
  final Video? video;
  final DownloadedVideo? offlineVideo;
  final bool television;

  const _MusicTvAudio({this.video, this.offlineVideo, this.television = true});

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    final locals = AppLocalizations.of(context)!;
    final controls = BlocBuilder<AudioPlayerCubit, AudioPlayerState>(
      builder: (context, audio) {
        final state = context.watch<PlayerCubit>().state;
        final current = state.currentlyPlaying ?? video;
        final offline = state.offlineCurrentlyPlaying ?? offlineVideo;
        final metadata = current?.musicMetadata ?? offline?.musicMetadata;
        final musicImages = metadata?.thumbnails ?? const <ImageObject>[];
        if (audio.error != null || state.mediaEvent.state == MediaState.error) {
          return _MusicPlaybackFailure(
              reason: player.playbackFailureReason,
              failure: player.recordingPlaybackFailure,
              offerInstanceSettings:
                  offline == null && isOnlineMusicPlaybackEntry(current),
              showBackup: offline == null &&
                  player.playbackFailureReason ==
                      PlaybackFailureReason.temporaryStreamFailure &&
                  PlayerCubit.supportsPlaybackBackup(current),
              onRetry: current == null && offline == null
                  ? player.resumeSession
                  : player.retryCurrentVideo);
        }
        if ((state.currentlyPlaying?.musicMetadata ??
                state.offlineCurrentlyPlaying?.musicMetadata) !=
            null) {
          return television
              ? const TvOverscan(child: MusicPlayer(television: true))
              : const MusicPlayer();
        }
        // The TV video route also hosts Listen mode for ordinary videos.
        // Its simpler transport works without inventing Music metadata.
        return Padding(
          padding: EdgeInsets.symmetric(
              horizontal: TvOverscan.horizontal, vertical: TvOverscan.vertical),
          child: Column(children: [
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: offline != null
                      ? OfflineVideoThumbnail(borderRadius: 16, video: offline)
                      : Thumbnail(
                          musicArtwork: metadata != null,
                          playbackSource: current?.playbackConnection ??
                              current?.backendPlayback,
                          images: musicImages.isNotEmpty
                              ? musicImages
                              : current?.videoThumbnails,
                          decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16))),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(metadata?.title ?? current?.title ?? offline?.title ?? '',
                maxLines: 2,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge),
            Text(metadata?.artist ?? current?.author ?? offline?.author ?? '',
                maxLines: 1),
            if (metadata?.album case final String album)
              Text(album, maxLines: 1),
            const SponsorSkipNoticeView(),
            if (audio.loading) const LinearProgressIndicator(),
            if (state.backendRecovery case final recovery?)
              BackendRecoveryNotice(recovery: recovery, compact: true),
            const PlaylistLoadingNotice(),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(
                  tooltip: locals.musicPrevious,
                  onPressed: state.hasQueue ? player.playPrevious : null,
                  icon: const Icon(Icons.skip_previous)),
              IconButton(
                  tooltip: locals.musicRewind,
                  onPressed: player.rewind,
                  icon: const Icon(Icons.fast_rewind)),
              IconButton.filled(
                  autofocus: true,
                  tooltip:
                      state.isPlaying ? locals.musicPause : locals.musicPlay,
                  onPressed: player.togglePlaying,
                  icon: Icon(state.isPlaying ? Icons.pause : Icons.play_arrow)),
              IconButton(
                  tooltip: locals.musicForward,
                  onPressed: player.fastForward,
                  icon: const Icon(Icons.fast_forward)),
              IconButton(
                  tooltip: locals.musicNext,
                  onPressed: state.hasQueue || player.hasMusicRequestSuccessor
                      ? player.playNext
                      : null,
                  icon: const Icon(Icons.skip_next)),
            ]),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                TextButton.icon(
                    key: const ValueKey('music-tv-sound'),
                    onPressed: () => showMusicSoundSheet(context, player),
                    icon: const Icon(Icons.tune),
                    label: Text(locals.musicSound)),
                if (player.canChangePlaybackInstance)
                  TextButton.icon(
                      key: const ValueKey('player-instance-open'),
                      onPressed: () =>
                          showPlayerInstancePicker(context, player: player),
                      icon: const Icon(Icons.language),
                      label: Text(locals.switchPlaybackInstance)),
              ],
            ),
          ]),
        );
      },
    );
    if (player.ownsAudioDecoder) {
      final decoder = context.select((PlayerCubit p) => p.runtimeAudioDecoder);
      if (decoder == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return BlocProvider.value(value: decoder, child: controls);
    }

    return BlocProvider(
      create: (_) => AudioPlayerCubit(
          AudioPlayerState(video: video, offlineVideo: offlineVideo),
          player,
          context.read<SettingsCubit>()),
      child: BlocListener<PlayerCubit, PlayerState>(
        listenWhen: (before, after) =>
            before.mediaCommand != after.mediaCommand &&
            after.mediaCommand != null,
        listener: (context, state) =>
            context.read<AudioPlayerCubit>().handleCommand(state.mediaCommand!),
        child: controls,
      ),
    );
  }
}
