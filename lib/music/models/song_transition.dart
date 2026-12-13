enum SongTransitionMode {
  seamless,
  pause,
  fade,
  crossfade;

  static SongTransitionMode? fromStorage(String? value) =>
      values.where((mode) => mode.name == value).firstOrNull;
}

// A zero duration disables crossfading for that type of manual selection.
const manualCrossfadeOffSeconds = 0;
const minSongTransitionSeconds = 1;
const maxSongTransitionSeconds = 10;
const defaultSongTransitionSeconds = 3;
