import 'package:clipious/content_filter/community_models.dart';
import 'package:clipious/utils/models/image_object.dart';

final _topicLabel = RegExp(r'^(.*?)\s+-\s+topic$', caseSensitive: false);

String? musicTopicArtistName(String? name) {
  if (name == null) return null;
  final artist = _topicLabel.firstMatch(name.trim())?.group(1)?.trim();
  return artist == null || artist.isEmpty ? null : artist;
}

String? musicUploaderChannelId(String? authorId, String? authorUrl) =>
    normalizeChannelId(authorId) ??
    normalizeChannelId(authorUrl) ??
    channelIdFromAuthorUrl(authorUrl);

class MusicArtist {
  final String id;
  final String name;
  final List<ImageObject> thumbnails;

  const MusicArtist({
    required this.id,
    required this.name,
    this.thumbnails = const [],
  });
}

/// A displayed artist may have a public catalog channel, or only a name.
class MusicArtistCredit {
  final String name;
  final String? id;

  /// A navigation link taken from an upload's author without recording credit.
  final bool inferredFromUploader;

  const MusicArtistCredit(
      {required this.name, this.id, this.inferredFromUploader = false});

  String get songArtistName => musicTopicArtistName(name) ?? name;

  /// Catalog responses may supply fewer channel links than artist names.
  /// A link belongs to a single occurrence, even when names are repeated.
  static List<MusicArtistCredit> fromCatalog(
      List<String> names, List<MusicArtist> links) {
    if (names.isEmpty) {
      return [
        for (final artist in links)
          MusicArtistCredit(name: artist.name, id: artist.id)
      ];
    }
    final channelIds = <String, List<String>>{};
    for (final artist in links.reversed) {
      (channelIds[artist.name] ??= []).add(artist.id);
    }
    // A partial set of links for identically named artists is ambiguous.
    channelIds.removeWhere((name, ids) =>
        names.where((label) => label == name).length != ids.length);
    return [
      for (final name in names)
        MusicArtistCredit(name: name, id: channelIds[name]?.removeLast()),
    ];
  }

  static MusicArtistCredit? forAuthor(
      String? author, String? authorId, String? authorUrl) {
    final id = musicUploaderChannelId(authorId, authorUrl);
    if (author == null || author.trim().isEmpty || id == null) return null;
    return MusicArtistCredit(name: author, id: id, inferredFromUploader: true);
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        if (id != null) 'id': id,
        if (inferredFromUploader) 'inferredFromUploader': true,
      };

  static List<MusicArtistCredit> parseList(Object? json) {
    if (json is! List) return const [];
    final credits = <MusicArtistCredit>[];
    for (final row in json.take(64)) {
      if (row is! Map || row['name'] is! String) continue;
      final name = row['name'] as String;
      if (name.trim().isEmpty ||
          name.length > 1024 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
        continue;
      }
      final id = row['id'];
      credits.add(MusicArtistCredit(
          name: name,
          id: id is String ? normalizeChannelId(id) : null,
          inferredFromUploader: row['inferredFromUploader'] == true));
    }
    return credits;
  }
}

/// Compare ordered catalog credits across copies of one recording. Missing
/// links and uploader guesses cannot establish or contradict a performer.
/// Stop at the first conflict and discard the accumulated IDs.
bool mergeMusicPerformerIds(
    Map<int, String> observed, Iterable<MusicArtistCredit> credits) {
  for (final (position, credit) in credits.indexed) {
    if (credit.inferredFromUploader) continue;
    final id = normalizeChannelId(credit.id);
    if (id != null && observed.putIfAbsent(position, () => id) != id) {
      return false;
    }
  }
  return true;
}

extension MusicCreditList on List<MusicArtistCredit> {
  List<MusicArtistCredit> withTopicUploader(
      String? author, String? authorId, String? authorUrl,
      {String? fallback}) {
    final topic = musicTopicArtistName(author);
    if (topic == null) return this;
    final id = musicUploaderChannelId(authorId, authorUrl);
    if (id == null || any((credit) => credit.id == id)) return this;
    final credits = isEmpty && fallback != null
        ? [MusicArtistCredit(name: fallback)]
        : this;
    final match = credits
        .where((credit) => credit.songArtistName.trim() == topic)
        .singleOrNull;
    if (match == null || match.id != null) return this;
    return [
      for (final credit in credits)
        if (credit == match)
          MusicArtistCredit(
              name: credit.name, id: id, inferredFromUploader: true)
        else
          credit,
    ];
  }

  List<String> get artistNames => [for (final credit in this) credit.name];

  List<MusicArtist> get artistLinks => [
        for (final credit in this)
          if (credit.id case final id?) MusicArtist(id: id, name: credit.name),
      ];
}
