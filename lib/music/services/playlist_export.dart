import 'dart:convert';

import 'package:xml/xml.dart';

/// A row is an occurrence, even when the provider reuses its track ID.
typedef PlaylistExportTrack = ({
  String? title,
  String? artist,
  String? album,
  int? durationSeconds,
  String? sourceId,
});

class PlaylistExport {
  final String name;
  final List<PlaylistExportTrack> tracks;

  const PlaylistExport(this.name, this.tracks);

  static List<PlaylistExport> parse(String source) {
    final text =
        (source.startsWith('\uFEFF') ? source.substring(1) : source).trim();
    final playlists = text.startsWith('<') ? _apple(text) : _spotify(text);
    if (playlists.isEmpty) throw const FormatException('No playlists');
    return playlists;
  }
}

List<PlaylistExport> _spotify(String text) {
  final export = _map(jsonDecode(text));
  final playlists = export['playlists'];
  if (playlists is! List) throw const FormatException('Expected Spotify JSON');
  return [
    for (final value in playlists)
      if (_map(value)['items'] case final List items)
        PlaylistExport(
          _string(_map(value)['name']) ?? '',
          [
            for (final item in items) _spotifyTrack(_map(item)),
          ],
        ),
  ];
}

PlaylistExportTrack _spotifyTrack(Map<Object?, Object?> item) {
  final track = _map(item['track']);
  final local = _map(item['localTrack']);
  return (
    title: _string(track['trackName']) ??
        _string(local['trackName']) ??
        _string(item['localTrack']),
    artist: _string(track['artistName']) ?? _string(local['artistName']),
    album: _string(track['albumName']) ?? _string(local['albumName']),
    durationSeconds: _seconds(track['durationMs'] ?? track['duration_ms']),
    sourceId: _string(track['trackUri']),
  );
}

List<PlaylistExport> _apple(String text) {
  final root = XmlDocument.parse(text).rootElement;
  if (root.name.local != 'plist') {
    throw const FormatException('Expected Apple Music property list');
  }
  final library = _dictionary(root.getElement('dict'));
  final tracks = _dictionary(library['Tracks']);
  final playlists = _array(library['Playlists']);
  return [
    for (final element in playlists) _applePlaylist(element, tracks),
  ];
}

PlaylistExport _applePlaylist(
    XmlElement element, Map<String, XmlElement> tracks) {
  final playlist = _dictionary(element);
  return PlaylistExport(
    _string(playlist['Name']?.innerText) ?? '',
    [
      for (final item in _array(playlist['Playlist Items']))
        _appleTrack(_dictionary(item)['Track ID']?.innerText.trim(), tracks),
    ],
  );
}

PlaylistExportTrack _appleTrack(String? id, Map<String, XmlElement> tracks) {
  final track = _dictionary(tracks[id]);
  return (
    title: _string(track['Name']?.innerText),
    artist: _string(track['Artist']?.innerText),
    album: _string(track['Album']?.innerText),
    durationSeconds: _seconds(track['Total Time']?.innerText),
    sourceId: _string(track['Persistent ID']?.innerText) ?? id,
  );
}

Iterable<XmlElement> _array(XmlElement? element) =>
    element?.name.local == 'array' ? element!.childElements : const [];

Map<String, XmlElement> _dictionary(XmlElement? element) {
  if (element?.name.local != 'dict') return const {};
  final fields = element!.childElements.iterator;
  final result = <String, XmlElement>{};
  while (fields.moveNext()) {
    final key = fields.current;
    if (key.name.local != 'key' || !fields.moveNext()) {
      throw const FormatException('Invalid Apple Music property list');
    }
    result[key.innerText] = fields.current;
  }
  return result;
}

Map<Object?, Object?> _map(Object? value) =>
    value is Map<Object?, Object?> ? value : const {};

String? _string(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

int? _seconds(Object? value) {
  final ms = value is int ? value : int.tryParse('$value');
  return ms != null && ms > 0 ? (ms / 1000).round() : null;
}
