import '../../extensions.dart';
import '../../videos/models/adaptive_format.dart';
import '../../videos/models/video.dart';
import 'watch_audio_track.dart';

/// Gives the player and saved-source preparation the same Music track choices.
({
  Map<String, AdaptiveFormat> adaptive,
  Set<String> combined,
  Map<String, List<AudioTrack?>> tracks,
  bool hasTrackLabels,
}) collectAudioStreamSources(
  Video video,
  String? Function(String) admit, {
  required bool music,
  bool includeCombined = true,
  bool identifyWatchTracks = false,
}) {
  final audioByUrl = <String, AdaptiveFormat>{};
  final combined = <String>{};
  final tracks = <String, List<AudioTrack?>>{};
  void rememberTrack(String url, AudioTrack? track) {
    if (music || identifyWatchTracks) (tracks[url] ??= []).add(track);
  }

  final adaptive = (video.adaptiveFormats ?? const <AdaptiveFormat>[])
      .where((format) => (music || !includeCombined
              ? format.type.trim().toLowerCase()
              : format.type)
          .startsWith('audio/'))
      .sortByReversed((format) => int.tryParse(format.bitrate ?? '') ?? 0);
  for (final format in adaptive) {
    final url = admit(format.url);
    if (url == null) continue;
    audioByUrl.putIfAbsent(url, () => format);
    rememberTrack(url, format.audioTrack);
  }
  if (includeCombined) {
    for (final stream in (video.formatStreams ?? []).reversed) {
      if (stream.isLegacyHd720) continue;
      final url = admit(stream.url);
      if (url == null) continue;
      combined.add(url);
      rememberTrack(url, stream.audioTrack);
    }
  }
  final hasTrackLabels = music &&
      tracks.values.any(
          (tracks) => tracks.any((track) => watchAudioTrackId(track) != null));
  if (music) {
    final knownIds = <String, String?>{};
    final defaults = <String>{};
    for (final entry in tracks.entries) {
      final ids = entry.value.map(watchAudioTrackId).toSet();
      // Descriptions that disagree cannot establish what the URL plays.
      if (ids.length != 1) continue;
      final id = ids.single;
      knownIds[entry.key] = id;
      if (id != null &&
          entry.value.any((track) => track?.audioIsDefault == true)) {
        defaults.add(id);
      }
    }
    // A labeled default takes precedence across both format lists. With no
    // default label, ordinary unlabeled sources are the original recording.
    final selected = defaults.firstOrNull ??
        (knownIds.containsValue(null) ? null : knownIds.values.firstOrNull);
    bool sameTrack(String url) =>
        knownIds.containsKey(url) && knownIds[url] == selected;
    audioByUrl.removeWhere((url, _) => !sameTrack(url));
    combined
        .removeWhere((url) => !sameTrack(url) || audioByUrl.containsKey(url));
  }

  return (
    adaptive: audioByUrl,
    combined: combined,
    tracks: tracks,
    hasTrackLabels: hasTrackLabels,
  );
}
