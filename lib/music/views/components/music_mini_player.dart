import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_mini_player_preferences.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils.dart' show DeviceType, getDeviceType;
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_bloc/flutter_bloc.dart';

import 'music_library_actions.dart';
import 'music_player.dart'
    show
        MusicPlaybackLabels,
        MusicPlaybackTitles,
        watchMusicTransport,
        openCurrentMusicArtist;
import 'music_song_artists.dart';
import 'music_playback_artwork.dart';
import 'music_playback_toggles.dart';
import 'music_player_colors.dart';
import 'music_playing_source.dart';
import 'music_selection_feedback.dart';
import 'music_track_swipe.dart';

const _metadataPadding = EdgeInsets.symmetric(horizontal: 8);
const _artworkBreakpoint = 110.0;
const _artworkSpacing = 10.0;
const _errorIconPadding = EdgeInsets.only(left: 4);
const _errorIconSize = 20.0;

/// Compact presentation for the already-mounted shared audio player.
class MusicMiniPlayer extends StatelessWidget {
  const MusicMiniPlayer({super.key, this.height = targetHeight});

  final double height;

  @override
  Widget build(BuildContext context) {
    final showLyrics = !isTv &&
        context
            .select((SettingsCubit cubit) => cubit.state.musicMiniPlayerLyrics);
    final player = context.read<PlayerCubit>();
    Widget content(String? lyric) => MusicPlaybackTitles(
          builder: (context, labels) => ListenableBuilder(
            listenable: Listenable.merge([
              player.musicSelectionFeedback,
              player.musicAlternateUploadReady,
              player.musicRequestRevision,
              player.playlistLoadingRevision,
            ]),
            builder: (context, _) => _buildMiniPlayer(
                context,
                labels,
                lyric,
                player.musicSelectionFeedback.value,
                player.musicAlternateUploadReady.value),
          ),
        );
    if (!showLyrics) return content(null);
    return ValueListenableBuilder<String?>(
      valueListenable:
          context.select((PlayerCubit player) => player.currentMusicLyric),
      builder: (context, lyric, _) => content(lyric),
    );
  }

  Widget _buildMiniPlayer(BuildContext context, MusicPlaybackLabels labels,
      String? lyric, MusicSelectionStatus? selection, bool alternateReady) {
    context.select(
        (AppCubit? app) => (app?.state.server, app?.state.sessionRevision));
    final player = watchMusicTransport(context);
    final state = player.state;
    final pending = player.openingMusicEntry;
    final entry = _displayedEntry(player);
    final video = entry is Video ? entry : null;
    final offline = entry is DownloadedVideo ? entry : null;
    final music = video?.musicMetadata ?? offline?.musicMetadata;
    if (music == null) return const MusicSelectionNotice(compact: true);
    final rendition = video?.soundingMusicVersion;
    final displayEntry = rendition ?? offline;
    final displayMusic = rendition?.musicMetadata ?? music;
    final displayTitle =
        labels.titleOverride(displayEntry) ?? displayMusic.title;
    final artworkSize = height < targetHeight ? 40.0 : 48.0;
    final locals = AppLocalizations.of(context)!;
    final colors = musicPlayerColors(context);
    final surface = colors?.primaryContainer ?? const Color(0xff232323);
    final foreground = colors?.onPrimaryContainer ?? const Color(0xfff0f0f0);
    final supporting = colors?.onPrimaryContainer ?? const Color(0xffc2c2c2);
    const error = Color(0xffffa8a8);
    final text = Theme.of(context).textTheme;
    final onDevice = isLocalMusicPlaybackId(video?.videoId ?? offline?.videoId);
    final openAlbum = onDevice ? openDeviceAlbumAction(context, player) : null;
    final compactOnline = video != null &&
        !onDevice &&
        !isTv &&
        getDeviceType() == DeviceType.phone;
    final (layout, shortcut) = context.select((SettingsCubit cubit) => isTv
        ? (MusicMiniPlayerLayout.automatic, MusicMiniPlayerShortcut.automatic)
        : (
            cubit.state.musicMiniPlayerLayout,
            cubit.state.musicMiniPlayerShortcut
          ));
    final compact = switch (layout) {
      MusicMiniPlayerLayout.automatic => compactOnline,
      MusicMiniPlayerLayout.compact => true,
      MusicMiniPlayerLayout.transport => false,
    };
    final assignedShortcut = shortcut != MusicMiniPlayerShortcut.automatic;
    final customControls =
        assignedShortcut || layout != MusicMiniPlayerLayout.automatic;
    final bookmark = video != null && !onDevice && (compact || customControls)
        ? MusicLibraryEntry.song(video)
        : null;
    final byline = labels.artistByline(displayEntry, displayMusic.artist);
    final artist = onDevice && byline.isEmpty ? locals.onDevice : byline;
    final recovery = onDevice || pending != null ? null : state.backendRecovery;
    final failed = pending == null &&
        (player.playbackStatus == MediaState.error ||
            recovery?.phase == BackendRecoveryPhase.failed);
    final busy = selection?.failed == false ||
        !failed &&
            (player.isMusicPlaybackLoading ||
                recovery?.phase == BackendRecoveryPhase.trying);
    final recoveryLabel = failed
        ? playbackFailureText(locals, player.playbackFailureReason,
            failure: player.recordingPlaybackFailure,
            recovery: recovery,
            music: true)
        : recovery?.phase == BackendRecoveryPhase.trying
            ? locals.backendTryingNamed(recovery!.label.isEmpty
                ? locals.backendDefault
                : recovery.label)
            : recovery?.phase == BackendRecoveryPhase.ready
                ? locals.backendReadyPaused
                : recovery?.phase == BackendRecoveryPhase.succeeded
                    ? locals.backendPlaybackResumed
                    : null;
    final selectionLabel =
        selection == null ? null : musicSelectionStatusLabel(locals, selection);
    final statusLabel = selectionLabel ??
        (!failed &&
                !onDevice &&
                pending == null &&
                alternateReady &&
                identical(rendition, video)
            ? locals.musicPlayingAnotherUpload
            : recoveryLabel);
    final length = video?.lengthSeconds ?? offline?.lengthSeconds;
    final duration = video?.liveNow == true ||
            (length == null &&
                (pending != null || player.observedMusicDuration == null))
        ? 0
        : pending == null
            ? player.duration.inMilliseconds
            : (length ?? 0) * 1000;
    // A buffered handoff can display its successor before the native clock
    // and completion event have moved off the previous queue occurrence.
    final clockMatchesEntry =
        pending == null || playbackQueueId(pending) == state.currentQueueId;
    final completed = clockMatchesEntry &&
        !state.isPlaying &&
        duration > 0 &&
        player.playbackStatus == MediaState.completed;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 22;
    final visibleLyric = pending == null && !largeText ? lyric : null;
    final subtitle = statusLabel ?? visibleLyric ?? artist;
    final app = context.read<AppCubit?>()?.state;
    VoidCallback? openArtist;
    if (!isTv &&
        !onDevice &&
        !largeText &&
        statusLabel == null &&
        visibleLyric == null &&
        pending == null &&
        artist.isNotEmpty &&
        entry != null &&
        app != null &&
        state.isMini) {
      final credits = playingArtistCredits(displayMusic, displayEntry);
      final occurrence = (
        app.profileId,
        app.sessionRevision,
        player.playlistGeneration,
        playbackQueueId(entry)
      );
      if (credits.isNotEmpty) {
        openArtist = () async {
          final selected = credits.length == 1
              ? credits.single
              : await chooseMusicSongArtist(
                  context,
                  credits,
                  (credit) => switch (credit.id) {
                        final id? => labels.artistName(
                            displayEntry,
                            MusicArtistIdentity.catalog(id),
                            credit.songArtistName),
                        null => credit.songArtistName,
                      });
          if (!context.mounted || selected == null) return;
          openCurrentMusicArtist(context, selected, occurrence,
              television: false, mini: true);
        };
      }
    }
    Icon errorIcon(Color color) => Icon(Icons.error_outline,
        key: const ValueKey('music-mini-error'),
        size: _errorIconSize,
        color: color);
    final inlineError =
        colors?.brightness == Brightness.light ? colors!.error : error;
    final supportingStyle =
        text.bodySmall?.copyWith(fontSize: 12, color: supporting);
    final artistLine = Text(subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: openArtist == null
            ? supportingStyle
            : supportingStyle?.copyWith(
                decoration: TextDecoration.underline,
                decorationColor: supporting.withValues(alpha: 0.55),
              ));
    final title = Text(
        largeText && selectionLabel != null ? selectionLabel : displayTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: text.bodyMedium?.copyWith(
            fontSize: 16,
            color: foreground,
            fontWeight: compact ? FontWeight.bold : FontWeight.w600));
    final controlStyle = IconButton.styleFrom(
      foregroundColor: foreground,
      padding: const EdgeInsets.all(10),
    );
    final close = IconButton(
      key: const ValueKey('music-mini-close'),
      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
      onPressed: player.hide,
      style: controlStyle,
      icon: const Icon(Icons.close_rounded, size: 20),
    );
    final artwork = MusicPlaybackArtwork(
      music: music,
      video: video,
      offline: offline,
      placeholder: ColoredBox(
        color: Theme.of(context).colorScheme.primaryContainer,
        child: const Center(child: Icon(Icons.music_note_rounded)),
      ),
    );
    Widget progress(BuildContext context, BoxConstraints _) =>
        LinearProgressIndicator(
          key: const ValueKey('music-mini-progress'),
          value: busy
              ? null
              : !clockMatchesEntry || duration <= 0
                  ? 0.0
                  : context.select((PlayerCubit p) =>
                      (p.state.position.inMilliseconds / duration)
                          .clamp(0.0, 1.0)),
          color: failed ? error : foreground,
          backgroundColor: foreground.withValues(alpha: 0.15),
          semanticsLabel: selectionLabel ?? locals.musicPosition,
        );

    return MusicTrackSwipe(
        compact: true,
        child: ColoredBox(
          color: surface,
          child: SizedBox(
            key: const ValueKey('music-mini-player'),
            height: height,
            child: Column(children: [
              Expanded(
                child: LayoutBuilder(builder: (context, bounds) {
                  final inlinePrevious =
                      !compact && state.hasQueue && bounds.maxWidth >= 366;
                  final inlineSave = compact &&
                      bookmark != null &&
                      (!assignedShortcut || bounds.maxWidth >= 350);
                  final inlineNext = shortcut == MusicMiniPlayerShortcut.next ||
                      (!compact &&
                          !assignedShortcut &&
                          (state.hasQueue ||
                              player.hasMusicRequestSuccessor ||
                              customControls));
                  final menu = _CompactQueueMenu(
                      style: controlStyle,
                      showPrevious: !inlinePrevious,
                      showNext: !inlineNext,
                      bookmark: inlineSave ? null : bookmark);
                  return Row(children: [
                    Expanded(
                      child: _MiniPlayerMetadataOverflow(
                        artworkSize: artworkSize,
                        title: title,
                        artist: artist,
                        artistStyle: supportingStyle,
                        measureArtist:
                            statusLabel == null && visibleLyric == null,
                        failed: failed,
                        onRetry: selection != null && selection.failed
                            ? () => player.retryMusicSelection(selection)
                            : null,
                        onRecovery: selection?.failure != null
                            ? () => showMusicSelectionRecovery(
                                context, player, selection!)
                            : null,
                        controlStyle: controlStyle,
                        child: Semantics(
                          liveRegion: selection != null,
                          button: true,
                          label: [
                            locals.musicNowPlaying,
                            displayTitle,
                            if (artist.isNotEmpty) artist,
                            if ((statusLabel ?? visibleLyric) case final line?)
                              line,
                          ].join(', '),
                          onTap: player.showBigPlayer,
                          onLongPress: openAlbum,
                          customSemanticsActions: {
                            if (openAlbum != null)
                              CustomSemanticsAction(
                                  label: locals.musicOpenAlbum): openAlbum,
                            if (openArtist != null)
                              CustomSemanticsAction(
                                  label: locals.musicOpenArtist): openArtist,
                          },
                          excludeSemantics: true,
                          child: InkWell(
                            key: const ValueKey('music-mini-expand'),
                            onTap: player.showBigPlayer,
                            onLongPress: openAlbum,
                            excludeFromSemantics: true,
                            child:
                                LayoutBuilder(builder: (context, constraints) {
                              final width = constraints.maxWidth;
                              final showArtwork = width >= _artworkBreakpoint;
                              final showError = failed && !showArtwork;
                              final padding =
                                  _metadataHorizontalPadding(width, showError);
                              return Padding(
                                padding: padding,
                                child: Row(children: [
                                  if (showArtwork) ...[
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: SizedBox.square(
                                        key: const ValueKey(
                                            'music-mini-artwork'),
                                        dimension: artworkSize,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            artwork,
                                            if (failed)
                                              ColoredBox(
                                                color: Colors.black
                                                    .withValues(alpha: 0.6),
                                                child: Center(
                                                    child: errorIcon(error)),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: _artworkSpacing),
                                  ],
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (largeText)
                                          Flexible(
                                            child: LayoutBuilder(
                                              builder: (context, bounds) =>
                                                  FittedBox(
                                                fit: BoxFit.scaleDown,
                                                alignment: Alignment.centerLeft,
                                                child: SizedBox(
                                                    width: bounds.maxWidth,
                                                    child: title),
                                              ),
                                            ),
                                          )
                                        else
                                          title,
                                        if (!largeText && subtitle.isNotEmpty)
                                          if (openArtist == null)
                                            artistLine
                                          else
                                            InkWell(
                                              key: const ValueKey(
                                                  'music-mini-artist'),
                                              onTap: openArtist,
                                              child: artistLine,
                                            ),
                                      ],
                                    ),
                                  ),
                                  if (showError &&
                                      width - padding.horizontal >=
                                          _errorIconSize +
                                              _errorIconPadding.horizontal)
                                    Padding(
                                      padding: _errorIconPadding,
                                      child: errorIcon(inlineError),
                                    ),
                                ]),
                              );
                            }),
                          ),
                        ),
                      ),
                    ),
                    if (compact)
                      customControls ||
                              state.hasQueue ||
                              player.hasMusicRequestSuccessor ||
                              !player.playlistComplete
                          ? menu
                          : close,
                    if (inlineSave)
                      MusicBookmarkButton(
                        key: ValueKey(('music-mini-bookmark', bookmark.id)),
                        entry: bookmark,
                        iconStyle: controlStyle,
                      ),
                    if (inlinePrevious)
                      IconButton(
                        key: const ValueKey('music-mini-previous'),
                        tooltip: locals.musicPrevious,
                        onPressed: player.playPrevious,
                        style: controlStyle,
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                    IconButton(
                      key: const ValueKey('music-mini-play'),
                      tooltip: state.isPlaying
                          ? locals.musicPause
                          : locals.musicPlay,
                      onPressed: pending == null ? player.togglePlaying : null,
                      style: controlStyle,
                      icon: Icon(state.isPlaying
                          ? Icons.pause_rounded
                          : completed
                              ? Icons.replay_rounded
                              : Icons.play_arrow_rounded),
                    ),
                    if (!customControls && inlineNext)
                      IconButton(
                        key: const ValueKey('music-mini-next'),
                        tooltip: locals.musicNext,
                        onPressed: player.playNext,
                        style: controlStyle,
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                    if (customControls && inlineNext)
                      _MiniNextButton(style: controlStyle),
                    if (shortcut == MusicMiniPlayerShortcut.repeat)
                      MusicRepeatButton(
                        controlKey: const ValueKey('music-mini-repeat'),
                        style: controlStyle,
                        selectedBackgroundColor:
                            foreground.withValues(alpha: 0.22),
                      ),
                    if (shortcut == MusicMiniPlayerShortcut.shuffle)
                      MusicShuffleButton(
                        controlKey: const ValueKey('music-mini-shuffle'),
                        style: controlStyle,
                        selectedBackgroundColor:
                            foreground.withValues(alpha: 0.22),
                      ),
                    if (shortcut == MusicMiniPlayerShortcut.like &&
                        entry != null)
                      MusicPlaybackLikeButton(
                          entry: entry, miniPlayer: true, style: controlStyle),
                    if (!compact) customControls ? menu : close,
                  ]);
                }),
              ),
              // Keep clock ticks out of the swipe area's layout and paint.
              SizedBox(
                width: double.infinity,
                height: 3,
                child: RepaintBoundary(child: LayoutBuilder(builder: progress)),
              ),
            ]),
          ),
        ));
  }
}

IdedVideo? _displayedEntry(PlayerCubit player) =>
    player.openingMusicEntry ??
    player.state.currentlyPlaying ??
    player.state.offlineCurrentlyPlaying;

EdgeInsets _metadataHorizontalPadding(double width, bool showError) =>
    showError &&
            width <
                _metadataPadding.horizontal +
                    _errorIconPadding.horizontal +
                    _errorIconSize
        ? EdgeInsets.zero
        : _metadataPadding;

/// Adds a separate action without taking over the metadata's expand gesture.
class _MiniPlayerMetadataOverflow extends StatelessWidget {
  const _MiniPlayerMetadataOverflow({
    required this.artworkSize,
    required this.title,
    required this.artist,
    required this.artistStyle,
    required this.measureArtist,
    required this.failed,
    required this.onRetry,
    required this.onRecovery,
    required this.controlStyle,
    required this.child,
  });

  final double artworkSize;
  final Text title;
  final String artist;
  final TextStyle? artistStyle;
  final bool measureArtist;
  final bool failed;
  final VoidCallback? onRetry;
  final VoidCallback? onRecovery;
  final ButtonStyle controlStyle;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          // Measure the labels at the width they have before adding the action.
          final hasArtwork = width >= _artworkBreakpoint;
          final showError = failed && !hasArtwork;
          final padding = _metadataHorizontalPadding(width, showError);
          final nonTextWidth = hasArtwork
              ? artworkSize + _artworkSpacing
              : showError
                  ? _errorIconSize + _errorIconPadding.horizontal
                  : 0.0;
          final labelWidth = (width - padding.horizontal - nonTextWidth)
              .clamp(0.0, double.infinity);
          const standardActionWidth = 48.0;
          // At narrow widths keep half the space available for single-tap expand.
          final actionWidth = (width / 2).clamp(0.0, standardActionWidth);
          final showDetails =
              _overflows(context, title.data!, title.style, labelWidth) ||
                  (measureArtist &&
                      _overflows(context, artist, artistStyle, labelWidth));
          return Row(children: [
            Expanded(child: child),
            if (showDetails || onRetry != null)
              SizedBox(
                width: actionWidth,
                child: IconButton(
                  key: ValueKey(onRetry == null
                      ? 'music-mini-song-details'
                      : 'music-mini-selection-retry'),
                  tooltip: onRetry == null
                      ? AppLocalizations.of(context)!.musicTrackDetails
                      : onRecovery == null
                          ? AppLocalizations.of(context)!.retry
                          : AppLocalizations.of(context)!
                              .playbackFailureDetails,
                  style: actionWidth == standardActionWidth
                      ? controlStyle
                      : controlStyle.copyWith(
                          padding:
                              const WidgetStatePropertyAll(EdgeInsets.zero),
                        ),
                  onPressed:
                      onRecovery ?? onRetry ?? () => _showDetails(context),
                  icon: Icon(
                      onRetry == null || onRecovery != null
                          ? Icons.info_outline_rounded
                          : Icons.refresh,
                      size: 20),
                ),
              ),
          ]);
        },
      );

  bool _overflows(
      BuildContext context, String value, TextStyle? style, double width) {
    if (value.isEmpty) return false;
    var effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle = effectiveStyle.copyWith(fontWeight: FontWeight.bold);
    }
    final painter = TextPainter(
      text: TextSpan(text: value, style: effectiveStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.localeOf(context),
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: width);
    final overflows = painter.didExceedMaxLines;
    painter.dispose();
    return overflows;
  }

  Future<void> _showDetails(BuildContext context) => showDialog<void>(
        context: context,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) => PlayerModalBackHandler(
          child: AlertDialog(
            title: Text(AppLocalizations.of(context)!.musicTrackDetails),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title.data!,
                    style: Theme.of(context).textTheme.titleMedium),
                if (artist.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(artist),
                ],
              ],
            ),
            actions: [
              TextButton(
                autofocus: isTv,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(MaterialLocalizations.of(context).closeButtonLabel),
              ),
            ],
          ),
        ),
      );
}

bool _canAdvance(PlayerCubit player, PlayerRepeat repeat) =>
    player.hasMusicRequestSuccessor ||
    player.state.playQueue.isNotEmpty ||
    !player.playlistComplete ||
    repeat != PlayerRepeat.noRepeat;

class _MiniNextButton extends StatelessWidget {
  final ButtonStyle style;

  const _MiniNextButton({required this.style});

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    final repeat =
        context.select((SettingsCubit cubit) => cubit.state.playerRepeatMode);
    final locals = AppLocalizations.of(context)!;
    return IconButton(
      key: const ValueKey('music-mini-next'),
      tooltip: locals.musicNext,
      onPressed: _canAdvance(player, repeat) ? player.playNext : null,
      style: style,
      icon: const Icon(Icons.skip_next_rounded),
    );
  }
}

class _CompactQueueMenu extends StatefulWidget {
  final ButtonStyle style;
  final bool showPrevious;
  final bool showNext;
  final MusicLibraryEntry? bookmark;

  const _CompactQueueMenu(
      {required this.style,
      required this.showPrevious,
      required this.showNext,
      this.bookmark});

  @override
  State<_CompactQueueMenu> createState() => _CompactQueueMenuState();
}

class _CompactQueueMenuState extends State<_CompactQueueMenu> {
  final _focus = FocusNode(debugLabel: 'Music mini player menu');
  bool _saving = false;

  Future<void> _saveBookmark(
      AppCubit app, MusicLibraryEntry bookmark, bool saved,
      {String? recommendationSourceKey}) async {
    final session = MusicLibrarySession(app,
        recommendationSourceKey: recommendationSourceKey);
    if (_saving || !session.isCurrent) return;
    setState(() => _saving = true);
    try {
      await session.setBookmark(bookmark, saved: saved);
    } catch (_) {
      if (mounted && session.isCurrent) {
        final locals = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(locals.musicLibraryActionError)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    final state = player.state;
    final app = context.read<AppCubit>();
    final session = app.state;
    final generation = player.playlistGeneration;
    final locals = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    final repeat =
        context.select((SettingsCubit cubit) => cubit.state.playerRepeatMode);
    final canAdvance = _canAdvance(player, repeat);

    String? displayedOccurrence() {
      final opening = player.openingMusicEntry;
      return opening == null
          ? player.state.currentQueueId
          : playbackQueueId(opening);
    }

    final occurrence = displayedOccurrence();
    final previous = state.playedVideos.lastOrNull;
    final next = state.playQueue.firstOrNull;

    // MenuItemButton restores focus before invoking its command on the next
    // frame. The player or its owning profile may have changed in between.
    bool stillCurrent() =>
        mounted &&
        !app.isClosed &&
        !player.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        app.state.sessionRevision == session.sessionRevision &&
        app.state.profileId == session.profileId &&
        app.state.server == session.server &&
        player.playlistGeneration == generation &&
        player.state.isMini &&
        !player.state.isHidden &&
        !player.state.isClosing &&
        displayedOccurrence() == occurrence;

    return MenuAnchor(
      childFocusNode: _focus,
      consumeOutsideTap: true,
      // Keep large menu labels inside the overlay on narrow screens.
      crossAxisUnconstrained: false,
      menuChildren: [
        if (widget.showPrevious)
          MenuItemButton(
            key: const ValueKey('music-mini-previous'),
            onPressed: () {
              if (stillCurrent() &&
                  player.state.playedVideos.lastOrNull == previous) {
                player.playPrevious();
              }
            },
            leadingIcon: const Icon(Icons.skip_previous_rounded),
            child: Text(locals.musicPrevious),
          ),
        if (widget.showNext)
          MenuItemButton(
            key: const ValueKey('music-mini-next'),
            onPressed: canAdvance
                ? () {
                    if (stillCurrent() &&
                        player.state.playQueue.firstOrNull == next) {
                      player.playNext();
                    }
                  }
                : null,
            leadingIcon: const Icon(Icons.skip_next_rounded),
            child: Text(locals.musicNext),
          ),
        if (widget.bookmark case final bookmark?)
          Builder(builder: (context) {
            final library = MusicLibraryService.forProfile(db, db.profileId);
            return ListenableBuilder(
              listenable: library.changes,
              builder: (context, _) {
                final saved = library.contains(bookmark.kind, bookmark.id);
                return MenuItemButton(
                  key: const ValueKey('music-mini-bookmark-menu'),
                  onPressed: _saving
                      ? null
                      : () {
                          if (stillCurrent()) {
                            unawaited(_saveBookmark(app, bookmark, !saved,
                                recommendationSourceKey: player
                                    .musicRecommendationSourceKeyForOccurrence(
                                        occurrence)));
                          }
                        },
                  leadingIcon:
                      Icon(saved ? Icons.bookmark : Icons.bookmark_border),
                  child: Text(
                      saved ? locals.musicRemoveSong : locals.musicSaveSong),
                );
              },
            );
          }),
        MenuItemButton(
          key: const ValueKey('music-mini-close'),
          onPressed: () {
            if (stillCurrent()) player.hide();
          },
          leadingIcon: const Icon(Icons.close_rounded),
          child: Text(material.closeButtonTooltip),
        ),
      ],
      builder: (context, controller, _) => PlayerModalBackHandler(
        active: controller.isOpen,
        onBack: () {
          controller.close();
          _focus.requestFocus();
        },
        child: IconButton(
          key: const ValueKey('music-mini-more'),
          tooltip: material.showMenuTooltip,
          style: widget.style,
          focusNode: _focus,
          onPressed: controller.isOpen ? controller.close : controller.open,
          icon: const Icon(Icons.more_vert_rounded),
        ),
      ),
    );
  }
}
