import '../../settings/models/db/server.dart';
import '../../videos/models/adaptive_format.dart';
import '../../videos/models/video.dart';
import '../media_source.dart';

typedef WatchAudioTrack = ({String id, String label});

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
