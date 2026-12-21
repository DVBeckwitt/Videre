import 'package:river_player/river_player.dart';

import '../../settings/models/db/server.dart';
import '../../videos/models/adaptive_format.dart';
import '../../videos/models/video.dart';
import '../media_source.dart';

typedef WatchAudioTrack = ({String id, String label});

const watchOriginalAudioPreference = 'original-audio';

bool watchAudioIsOriginal(String label) =>
    RegExp(r'\boriginal\b', caseSensitive: false).hasMatch(label);

String? originalWatchAudioId(List<WatchAudioTrack> tracks) {
  final originals = tracks.where((track) => watchAudioIsOriginal(track.label));
  return originals
          .where(
              (track) => !track.label.toLowerCase().contains('stable volume'))
          .singleOrNull
          ?.id ??
      originals.singleOrNull?.id;
}

bool watchAudioIsLocalId(String? id) =>
    id?.contains('.manifest-local-') == true;

String watchManifestTrackLabel(BetterPlayerAsmsAudioTrack track) {
  final label = track.label?.trim();
  final parts = [
    label?.isNotEmpty == true ? label! : track.language ?? 'Audio',
    if (track.isOriginal && !watchAudioIsOriginal(label ?? '')) 'Original',
    if (track.isAutoDubbed && !(label ?? '').toLowerCase().contains('dub'))
      'Auto-dubbed'
    else if (track.isDubbed && !(label ?? '').toLowerCase().contains('dub'))
      'Dubbed',
    if (track.variant != null &&
        !(label ?? '').toLowerCase().contains(track.variant!.toLowerCase()))
      track.variant!,
  ];
  return parts.join(' · ');
}

String? _manifestSemanticId(BetterPlayerAsmsAudioTrack track) {
  final language = watchAudioLanguage(track.language);
  if (language == null) return null;
  final role = track.isOriginal
      ? 'original'
      : track.isAutoDubbed
          ? 'auto-dubbed'
          : track.isDubbed
              ? 'dubbed'
              : null;
  if (role == null) return null;
  return '$language.$role${track.variant == null ? '' : '.stable-volume'}';
}

/// Adaptation set numbers identify a rendition only within this manifest.
/// Language and named roles can be saved across videos if unique.
String? watchManifestTrackId(
    BetterPlayerAsmsAudioTrack track, List<BetterPlayerAsmsAudioTrack> tracks) {
  final language = watchAudioLanguage(track.language);
  final semantic = _manifestSemanticId(track);
  if (semantic != null &&
      tracks.where((other) => _manifestSemanticId(other) == semantic).length ==
          1) {
    return semantic;
  }
  if (language != null &&
      tracks
              .where((other) => watchAudioLanguage(other.language) == language)
              .length ==
          1) {
    return language;
  }
  final setId = track.adaptationSetId;
  if (setId == null ||
      tracks.where((other) => other.adaptationSetId == setId).length != 1) {
    return null;
  }
  return '${language ?? 'und'}.manifest-local-$setId';
}

typedef WatchManifestAudio = ({
  WatchAudioTrack choice,
  BetterPlayerAsmsAudioTrack track
});

Future<List<WatchManifestAudio>> watchManifestAudioOptions(String body) async {
  final parsed =
      await BetterPlayerAsmsUtils.parse(body, 'https://manifest.invalid/dash');
  final tracks = parsed.audios ?? const <BetterPlayerAsmsAudioTrack>[];
  return [
    for (final track in tracks)
      if (watchManifestTrackId(track, tracks) case final id?)
        (choice: (id: id, label: watchManifestTrackLabel(track)), track: track),
  ];
}

/// A default is only known when the manifest identifies a unique track at
/// its highest applicable priority. Multiple main/original renditions can
/// leave their final selection to the decoder, including Stable Volume.
BetterPlayerAsmsAudioTrack? defaultWatchManifestTrack(
    List<BetterPlayerAsmsAudioTrack> tracks) {
  final defaults = tracks.where((track) => track.isDefault);
  if (defaults.isNotEmpty) return defaults.singleOrNull;
  final mains = tracks.where((track) => track.isMain);
  if (mains.isNotEmpty) return mains.singleOrNull;
  final originals = tracks.where((track) => track.isOriginal);
  if (originals.isNotEmpty) return originals.singleOrNull;
  return tracks.singleOrNull;
}

WatchManifestAudio? defaultWatchManifestAudio(
    List<WatchManifestAudio> options) {
  final selected =
      defaultWatchManifestTrack(options.map((option) => option.track).toList());
  return options
      .where((option) => identical(option.track, selected))
      .singleOrNull;
}

const watchAudioTrackSetting = 'watch-preferred-audio-track';
const watchAudioTrackLabelSetting = 'watch-preferred-audio-track-label';

/// The listener's preferred track and the last successfully admitted Video URL.
/// The URL is transient and must be matched against the current response.
typedef WatchAudioPreference = ({String? trackId, String? progressiveUrl});

/// The manifest the Watch decoder admitted and the audio track it selected.
/// It belongs to the response/occurrence that mounted it, never the queue.
typedef WatchManifestSource = ({
  String url,
  bool dash,
  String? inlineDashManifest,
  bool generated,
  String? language,
  String? label,
  String? trackId,
});

final _languageTag = RegExp(r'^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{2,8})*$');

String? watchAudioLanguage(String? id) {
  final tag = id?.split('.').first.toLowerCase();
  if (tag == null || !_languageTag.hasMatch(tag)) return null;
  return const {'und', 'mul', 'zxx'}.contains(tag.split('-').first)
      ? null
      : tag;
}

/// A native player can identify a language without identifying a rendition.
/// Only resolve that language when the provider offers one matching variant.
String? preferredWatchAudioTrack(
    String? preference, List<WatchAudioTrack> tracks,
    {String? preferredLabel}) {
  if (preference == null) return null;
  if (preference == watchOriginalAudioPreference) {
    return originalWatchAudioId(tracks);
  }
  if (tracks.any((track) => track.id == preference)) return preference;
  final language = watchAudioLanguage(preference);
  if (language == null) return null;
  final candidates =
      tracks.where((track) => watchAudioLanguage(track.id) == language);
  if (preferredLabel != null && preferredLabel.isNotEmpty) {
    final sameLabel = candidates.where((track) =>
        track.label.trim().toLowerCase() ==
        preferredLabel.trim().toLowerCase());
    if (sameLabel.isNotEmpty) return sameLabel.singleOrNull?.id;
  }
  // A language-only selection has no variant to preserve. Never collapse two
  // differently named variants into a match just because they share a language.
  return preference.contains('.') ? null : candidates.singleOrNull?.id;
}

String? watchAudioTrackId(AudioTrack? track) {
  final id = track?.id.trim();
  return id == null || id.isEmpty ? null : id;
}

/// A muxed source proves a track only when its admitted URL matches exactly
/// and every matching format names the same track. Itag and resolution do not
/// describe the selected audio.
String? watchAudioTrackIdForProgressiveUrl(
    Video video, Server server, String url) {
  final ids = {
    for (final stream in video.formatStreams ?? const [])
      if (!stream.isLegacyHd720 &&
          proxiedPlaybackMediaUrl(stream.url, server) == url)
        watchAudioTrackId(stream.audioTrack),
  };
  return ids.length == 1 ? ids.single : null;
}
