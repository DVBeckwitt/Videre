import '../content_filter/community_models.dart';
import '../music/models/music_artist.dart';
import '../music/models/music_track.dart';
import '../videos/models/video.dart';

enum RecommendationDomain { video, music }

enum MusicDiscoveryVariety { familiar, balanced, newArtists }

/// Local retrieval evidence for the current Home batch. Only ranking uses it.
typedef VideoDiscoverySubject = ({String? query, String? relatedSeedId});

const maximumRecommendationInterests = 32;
const maximumRecommendationInterestLength = 80;

enum RecommendationFeedback {
  like,
  save,
  dislike,
  notInterested,
  block,
  unblock,
}

/// Catalog metadata only. Playback URLs, artwork URLs and account credentials
/// never enter the recommendation engine or its durable taste snapshot.
class RecommendationCandidate {
  final String id;
  final Map<String, Object?> data;

  const RecommendationCandidate._(this.id, this.data);

  factory RecommendationCandidate.video(Video video,
      {bool isSubscribed = false}) {
    final id = video.videoId;
    return RecommendationCandidate._(id, {
      'id': id,
      'title': _text(video.title, 1000),
      'author': _text(video.author, 300),
      'authorId': _text(
          normalizeChannelId(video.authorId) ??
              channelIdFromAuthorUrl(video.authorUrl) ??
              video.authorId,
          128),
      'durationSeconds': _seconds(video.lengthSeconds),
      'keywords': video.keywords.take(64).map((s) => _text(s, 100)).toList(),
      'description': _text(video.description, 4000),
      'genre': _text(video.genre, 100),
      'category': _text(video.genre, 100),
      // Stock Music search can return ordinary uploads with catalog labels.
      'isMusic': video.musicMetadata?.isArtTrack == true,
      if (video.isShort) 'isShort': true,
      'publishedMs': video.published == null ? null : video.published! * 1000,
      'isLive': video.liveNow == true,
      'isUpcoming': video.isUpcoming == true,
      'viewCount': video.viewCount,
      'likeCount': video.likeCount,
      'isSubscribed': isSubscribed,
    });
  }

  factory RecommendationCandidate.music(MusicTrack track) =>
      RecommendationCandidate.fromMusicVideo(track.toVideo());

  factory RecommendationCandidate.fromMusicVideo(Video video) {
    final metadata = video.musicMetadata;
    final uploader =
        musicUploaderChannelId(video.authorId, video.authorUrl) ?? '';
    final catalogCredit = metadata?.artistCredits.firstOrNull;
    // MusicTrack can synthesize unlinked credits from ordinary display names.
    // A name without a channel link needs catalog or distributor evidence.
    final primary = catalogCredit != null &&
            !catalogCredit.inferredFromUploader &&
            (normalizeChannelId(catalogCredit.id) != null ||
                metadata?.isArtTrack == true)
        ? catalogCredit
        : video.stockArtTrackCredits.firstOrNull;
    final creditedName = _text(primary?.name, 300).trim();
    final creditedArtist = creditedName.isNotEmpty;
    final performerId = creditedArtist ? normalizeChannelId(primary?.id) : null;
    final artist = creditedArtist
        ? creditedName
        : _text(metadata?.artist ?? video.author, 300).trim();
    // The same linked recording artist can perform on multiple upload channels.
    final artistKey = switch (performerId) {
      final id? => 'artist:$id',
      _ when uploader.isNotEmpty && !creditedArtist => 'uploader:$uploader',
      _ when artist.isNotEmpty => 'name:${artist.toLowerCase()}',
      _ => 'track:${video.videoId}',
    };
    return RecommendationCandidate._(video.videoId, {
      'id': video.videoId,
      'title': _text(metadata?.title ?? video.title, 1000),
      'author': _text(video.author ?? artist, 300),
      'authorId': uploader,
      'artist': artist,
      'artistKey': artistKey,
      if (creditedArtist) 'creditedArtist': true,
      'durationSeconds': _seconds(video.lengthSeconds),
      // The upload category "Music" is not a musical genre.
      'genre': null,
      'isLive': video.liveNow == true,
    });
  }

  static final _id = RegExp(r'^[A-Za-z0-9_-]{11}$');
  bool get validId => _id.hasMatch(id);
  bool get valid => validId && (data['title'] as String).isNotEmpty;

  String get creatorKey =>
      (data['artistKey'] ?? data['authorId'] ?? '') as String;

  static String _text(String? text, int limit) {
    // A string cannot have more Unicode code points than UTF-16 code units.
    if (text == null || text.length <= limit) return text ?? '';
    return String.fromCharCodes(text.runes.take(limit));
  }

  static int? _seconds(int? seconds) =>
      seconds != null && seconds >= 0 && seconds <= 604800 ? seconds : null;
}

class RecommendedItem<T> {
  final T item;
  final double score;
  final String reason;

  const RecommendedItem(this.item, {required this.score, required this.reason});
}

class RecommendationInterest {
  final String id;
  final String label;
  final String? category;
  final List<String> topics;
  final List<String> queries;
  final bool canPrefetch;

  const RecommendationInterest._(this.id, this.label, this.category,
      this.topics, this.queries, this.canPrefetch);

  static RecommendationInterest? _parse(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final label = value['label'];
    final category = value['category'];
    final queries = _boundedStrings(value['queries'], 3);
    if (id is! String ||
        id.isEmpty ||
        id.length > 512 ||
        label is! String ||
        label.isEmpty ||
        label.length > 512 ||
        (category != null && (category is! String || category.length > 64)) ||
        queries.isEmpty) {
      return null;
    }
    return RecommendationInterest._(
        id,
        label,
        category as String?,
        _boundedStrings(value['topics'], 5),
        queries,
        value['canPrefetch'] != false);
  }
}

List<String> _boundedStrings(Object? value, int limit) =>
    List.unmodifiable((value is List ? value : const [])
        .whereType<String>()
        .where((text) => text.trim().isNotEmpty && text.length <= 512)
        .take(limit));

class RecommendationResult<T> {
  final List<RecommendedItem<T>> items;
  final bool available;
  final bool cancelled;
  final String? message;
  final Map<String, dynamic> summary;

  List<RecommendationInterest> get interests {
    final rows = summary['interestChips'];
    return rows is List
        ? List.unmodifiable(rows
            .take(4)
            .map(RecommendationInterest._parse)
            .whereType<RecommendationInterest>())
        : const [];
  }

  // Keep all six native proposals for rotation across bounded requests.
  List<String> get discoveryQueries =>
      _boundedStrings(summary['discoveryQueries'], 6);

  const RecommendationResult(
      {required this.items,
      required this.available,
      this.cancelled = false,
      this.message,
      this.summary = const {}});

  const RecommendationResult.unavailable([this.message])
      : items = const [],
        available = false,
        cancelled = false,
        summary = const {};

  const RecommendationResult.cancelled()
      : items = const [],
        available = false,
        cancelled = true,
        message = null,
        summary = const {};
}
