import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/watch_audio_track.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'player_modal_back_handler.dart';

/// A chooser is scoped to the video occurrence and decoder that opened it.
/// Rows capture track identity before a user can act on them.
class AudioLanguageTarget {
  final PlayerCubit player;
  final VideoPlayerCubit? video;
  final AudioPlayerCubit? audio;
  final bool Function() isCurrent;

  AudioLanguageTarget._(this.player, this.video, this.audio, this.isCurrent);

  static AudioLanguageTarget? capture(
      PlayerCubit player, MediaPlayerCubit media) {
    final current = player.state.currentlyPlaying;
    if (current == null) return null;
    final video =
        media is VideoPlayerCubit && !player.state.isAudio ? media : null;
    final audio = media is AudioPlayerCubit &&
            player.state.isAudio &&
            current.musicMetadata == null
        ? media
        : null;
    if (video == null && audio == null) return null;

    final queue = player.state.currentQueueId;
    final generation = player.backendPlaybackGeneration;
    final occurrence = player.playbackPositionGeneration;
    final profile = db.profileId;
    final mode = player.state.isAudio;
    return AudioLanguageTarget._(player, video, audio, () {
      return !media.isClosed &&
          !player.isClosed &&
          player.state.currentQueueId == queue &&
          player.backendPlaybackGeneration == generation &&
          player.playbackPositionGeneration == occurrence &&
          player.state.isAudio == mode &&
          !player.state.isClosing &&
          !player.state.isHidden &&
          player.state.currentlyPlaying?.videoId == current.videoId &&
          db.profileId == profile;
    });
  }

  List<String> get labels {
    if (video != null) return video!.getAudioTracks();
    final tracks = audio!.watchAudioTracks;
    return [
      for (final track in tracks)
        tracks.where((other) => other.label == track.label).length > 1
            ? '${track.label} (${track.id})'
            : track.label,
    ];
  }

  int? get playing {
    if (video != null) {
      final index = video!.selectedAudioTrack();
      return index >= 0 ? index : null;
    }
    return _listenIndex(audio!.selectedWatchAudioTrackId);
  }

  int? _listenIndex(String? id) {
    final index = audio!.watchAudioTracks.indexWhere((track) => track.id == id);
    return index >= 0 ? index : null;
  }

  int? get defaultIndex {
    final known = video != null
        ? video!.defaultWatchAudioTrackIndex
        : _listenIndex(audio!.defaultWatchAudioTrackId);
    return preferredDefault ? playing ?? known : known;
  }

  int? get originalIndex => video != null
      ? video!.originalWatchAudioTrackIndex
      : _listenIndex(audio!.originalWatchAudioTrackId);

  int? get preferredIndex => player.hasLocalWatchAudioChoice
      ? playing
      : video != null
          ? video!.preferredWatchAudioTrackIndex
          : _listenIndex(preferredWatchAudioTrack(
              player.watchAudioPreferenceId, audio!.watchAudioTracks,
              preferredLabel: player.savedWatchAudioLabel));

  bool get preferredOriginal =>
      !player.hasLocalWatchAudioChoice && player.watchAudioPreferenceIsOriginal;
  bool get preferredDefault =>
      player.watchAudioPreferenceId == null &&
      !preferredOriginal &&
      !player.hasLocalWatchAudioChoice;
  bool get unavailable =>
      !player.hasLocalWatchAudioChoice &&
      (video?.audioPreferenceUnavailable ?? audio!.audioPreferenceUnavailable);

  bool get canCheck =>
      video?.canCheckOtherAudioTracks ?? audio!.canCheckOtherAudioTracks;
  Future<bool> check() =>
      video?.checkOtherAudioTracks() ?? audio!.checkOtherAudioTracks();

  bool get hasOptions =>
      labels.length > 1 || (labels.isNotEmpty && playing == null);

  String? labelAt(int? index) {
    final options = labels;
    return index != null && index >= 0 && index < options.length
        ? options[index]
        : null;
  }

  String? get language {
    final index = playing;
    if (index == null) return null;
    if (video != null) {
      final tracks = video!.watchAudioTrackChoices;
      return tracks.elementAtOrNull(index)?.language;
    }
    return watchAudioLanguage(
        audio!.watchAudioTracks.elementAtOrNull(index)?.id);
  }

  bool localOnly(int index) =>
      video?.isWatchAudioTrackLocalOnly(index) ??
      watchAudioIsLocalId(audio!.watchAudioTracks.elementAtOrNull(index)?.id);

  /// Capture a fresh row action and verify the decoder's active track list.
  Future<bool>? Function() action(int? index, {bool original = false}) {
    final watchTracks = List.of(video?.watchAudioTrackChoices ?? const []);
    final listenTracks =
        List<WatchAudioTrack>.of(audio?.watchAudioTracks ?? const []);
    final source = video?.videoController?.betterPlayerDataSource;
    final discovered = video?.watchAudioTracksAreDiscovered == true;
    final watchLabels = List<String>.of(video?.getAudioTracks() ?? const []);
    return () {
      if (!isCurrent()) return null;
      if (video != null) {
        final active = video!.watchAudioTrackChoices;
        if ((!discovered &&
                !identical(
                    source, video!.videoController?.betterPlayerDataSource)) ||
            !listEquals(watchLabels, video!.getAudioTracks()) ||
            active.length != watchTracks.length ||
            watchTracks.indexed
                .any((entry) => !identical(entry.$2, active[entry.$1]))) {
          return null;
        }
        return video!.chooseWatchAudioTrack(index, original: original);
      }
      if (!listEquals(listenTracks, audio!.watchAudioTracks)) return null;
      return original
          ? audio!.selectOriginalWatchAudioTrack()
          : audio!.selectWatchAudioTrack(
              index == null ? null : listenTracks[index].id);
    };
  }
}

Future<void> showAudioLanguagePicker(
    BuildContext context, AudioLanguageTarget target,
    {bool television = false}) async {
  if (!target.isCurrent()) return;
  final panel = PlayerModalBackHandler(
    child: AudioLanguagePicker(target: target, television: television),
  );
  if (television || MediaQuery.sizeOf(context).width >= 600) {
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        alignment: television ? Alignment.center : Alignment.topRight,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: panel,
        ),
      ),
    );
  } else {
    await showSafeModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => panel,
    );
  }
}

class AudioLanguagePicker extends StatefulWidget {
  final AudioLanguageTarget target;
  final bool television;

  const AudioLanguagePicker(
      {super.key, required this.target, this.television = false});

  @override
  State<AudioLanguagePicker> createState() => _AudioLanguagePickerState();
}

class _AudioLanguagePickerState extends State<AudioLanguagePicker> {
  Object? _pending;
  Future<bool>? Function()? _retry;
  bool _checkFailed = false;
  bool _checked = false;

  void _close() {
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _select(Object key, Future<bool>? Function() action) async {
    if (_pending != null) return;
    final future = action();
    if (future == null) {
      _close();
      return;
    }
    setState(() {
      _pending = key;
      _retry = null;
    });
    bool success;
    try {
      success = await future;
    } catch (_) {
      success = false;
    }
    if (!mounted) return;
    if (success || !widget.target.isCurrent()) {
      _close();
    } else {
      setState(() {
        _pending = null;
        _retry = action;
      });
    }
  }

  Future<void> _check() async {
    if (_pending != null || !widget.target.isCurrent()) return;
    setState(() {
      _pending = 'check';
      _checkFailed = false;
    });
    bool success;
    try {
      success = await widget.target.check();
    } catch (_) {
      success = false;
    }
    if (!mounted) return;
    if (!widget.target.isCurrent()) {
      _close();
      return;
    }
    setState(() {
      _pending = null;
      _checked = success;
      _checkFailed = !success;
    });
  }

  Widget _row(
      Object key, String title, bool selected, Future<bool>? Function() action,
      {String? subtitle, bool enabled = true}) {
    final locals = AppLocalizations.of(context)!;
    return ListTile(
      key: ValueKey('audio-language-$key'),
      autofocus: enabled &&
          widget.television &&
          (selected ||
              (key == 'default' &&
                  (widget.target.unavailable || widget.target.labels.isEmpty))),
      selected: selected,
      enabled: enabled && _pending == null,
      leading: _pending == key
          ? const SizedBox.square(
              dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))
          : selected
              ? const Icon(Icons.check)
              : const SizedBox(width: 24),
      title: Text(title),
      subtitle: _pending == key &&
              !(key == 'default' &&
                  widget.target.video != null &&
                  widget.target.labels.isEmpty)
          ? Text(locals.audioSwitching)
          : subtitle == null
              ? null
              : Text(subtitle),
      onTap: enabled ? () => _select(key, action) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.target;
    return StreamBuilder(
      stream: target.video?.stream ?? target.audio?.stream,
      builder: (context, _) => StreamBuilder(
        stream: target.video?.videoController?.controllerEventStream,
        builder: (context, _) => _buildContent(context),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final target = widget.target;
    final locals = AppLocalizations.of(context)!;
    final labels = target.labels;
    final playing = target.labelAt(target.playing);
    final canCheck = target.canCheck && !_checked;
    final canChoose = labels.isNotEmpty || !target.preferredDefault;
    final canChooseDefault = labels.isNotEmpty ||
        (target.video?.canResetUnlistedWatchAudioPreference ?? true);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (node, event) {
        if (!widget.television ||
            !isOk(event.logicalKey, physicalKeyboardKey: event.physicalKey)) {
          return KeyEventResult.ignored;
        }
        // TV buttons activate on key-up. Consume the entire gesture so closing
        // the picker cannot send its final select event to the originating tab.
        if (event is KeyUpEvent) {
          final focus = FocusManager.instance.primaryFocus?.context;
          if (focus != null) {
            Actions.maybeInvoke(focus, const ActivateIntent());
          }
        }
        return KeyEventResult.handled;
      },
      child: SingleChildScrollView(
        key: const ValueKey('audio-language-picker'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(locals.audioLanguage,
                        style: Theme.of(context).textTheme.titleLarge),
                  ),
                  IconButton(
                    autofocus: widget.television &&
                        !(canChoose && canChooseDefault) &&
                        !canCheck,
                    tooltip:
                        MaterialLocalizations.of(context).closeButtonTooltip,
                    onPressed: _close,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(playing == null
                    ? locals.audioTracksUnknown
                    : locals.audioPlayingNow(playing)),
              ),
            ),
            if (target.unavailable)
              ListTile(
                selected: !target.preferredOriginal,
                leading:
                    !target.preferredOriginal ? const Icon(Icons.check) : null,
                title: Text(target.player.savedWatchAudioLabel != null
                    ? locals.audioNamedLanguageUnavailable(
                        target.player.savedWatchAudioLabel!)
                    : locals.audioLanguageUnavailable),
              ),
            if (canChoose) ...[
              _row('default', locals.audioLanguageDefault,
                  target.preferredDefault, target.action(null),
                  subtitle: target.labelAt(target.defaultIndex),
                  enabled: canChooseDefault),
              if (target.originalIndex != null || target.preferredOriginal)
                _row('original', locals.audioOriginal, target.preferredOriginal,
                    target.action(null, original: true),
                    subtitle: target.labelAt(target.originalIndex),
                    enabled: target.originalIndex != null),
              for (final (index, label) in labels.indexed)
                _row(
                    index,
                    label,
                    !target.preferredOriginal &&
                        !target.preferredDefault &&
                        target.preferredIndex == index,
                    target.action(index),
                    subtitle: target.localOnly(index)
                        ? locals.audioThisVideoOnly
                        : null),
            ],
            if (_retry case final retry?)
              ListTile(
                title: Text(locals.playbackAudioTrackSwitchFailed),
                trailing: TextButton(
                  autofocus: widget.television,
                  onPressed:
                      _pending == null ? () => _select('retry', retry) : null,
                  child: Text(locals.audioRetry),
                ),
              ),
            if (_pending == 'check')
              ListTile(
                title: Text(locals.audioChecking),
                leading: const CircularProgressIndicator(),
              )
            else if (_checkFailed)
              ListTile(
                title: Text(locals.audioCheckFailed),
                trailing: TextButton(
                  autofocus: widget.television,
                  onPressed: _check,
                  child: Text(locals.audioRetry),
                ),
              )
            else if (canCheck)
              ListTile(
                autofocus:
                    widget.television && !(canChoose && canChooseDefault),
                leading: const Icon(Icons.search),
                onTap: _check,
                title: Text(locals.audioCheckOther),
              )
            else if (labels.length == 1 && target.playing != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(locals.audioSingleTrack),
              ),
            if (canChoose)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(locals.audioLanguageScope),
              ),
          ],
        ),
      ),
    );
  }
}

class AudioLanguageShortcut extends StatelessWidget {
  final PlayerCubit player;
  final MediaPlayerCubit media;
  final bool compact;

  const AudioLanguageShortcut(
      {super.key,
      required this.player,
      required this.media,
      required this.compact});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: media.stream,
      builder: (context, _) => StreamBuilder(
        stream: media is VideoPlayerCubit
            ? (media as VideoPlayerCubit).videoController?.controllerEventStream
            : null,
        builder: (context, _) {
          final video =
              media is VideoPlayerCubit ? media as VideoPlayerCubit : null;
          if (video == null) return _shortcut(context);
          return ValueListenableBuilder<int>(
            valueListenable: video.watchAudioDiscoveryRevision,
            builder: (context, _, __) => _shortcut(context),
          );
        },
      ),
    );
  }

  Widget _shortcut(BuildContext context) {
    final target = AudioLanguageTarget.capture(player, media);
    if (target == null || !target.hasOptions) {
      return const SizedBox.shrink();
    }
    final locals = AppLocalizations.of(context)!;
    final label = target.labelAt(target.playing);
    final fullLabel =
        label == null ? locals.audioLanguage : locals.audioPlayingNow(label);
    final shortLabel = label == null
        ? null
        : compact
            ? (target.language?.split('-').first ??
                    label.characters.take(2).toString())
                .toUpperCase()
            : label;
    return Tooltip(
      message: '${locals.audioLanguage} · $fullLabel',
      child: TextButton(
        key: const ValueKey('audio-language-shortcut'),
        onPressed: () => showAudioLanguagePicker(context, target),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.volume_up_outlined),
            if (shortLabel != null) ...[
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: compact ? 28 : 136),
                child: Text(shortLabel,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
