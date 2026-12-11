import '../services/podcast_url.dart';

const podcastRefreshIntervals = [0, 15, 30, 60, 180, 360, 720, 1440];
const defaultPodcastRefreshMinutes = 60;

class PodcastTranscriptSource {
  static const maximumSources = 8;

  final Uri url;
  final String mimeType;
  final String? language;

  const PodcastTranscriptSource({
    required this.url,
    required this.mimeType,
    this.language,
  });

  Map<String, dynamic> toJson() => {
        'url': url.toString(),
        'mimeType': mimeType,
        if (language != null) 'language': language,
      };

  static List<PodcastTranscriptSource> parseList(Iterable<Object?> rows,
      {Uri? base}) {
    final sources = <Uri, PodcastTranscriptSource>{};
    for (final row in rows) {
      final source = _tryParse(row, base: base);
      if (source == null) continue;
      sources.putIfAbsent(source.url, () => source);
      if (sources.length == maximumSources) break;
    }
    return List.unmodifiable(sources.values);
  }

  static PodcastTranscriptSource? _tryParse(Object? value, {Uri? base}) {
    if (value is! Map ||
        value['url'] is! String ||
        value['mimeType'] is! String) {
      return null;
    }
    final link = (value['url'] as String).trim();
    final type = value['mimeType'] as String;
    if (link.isEmpty || link.length > 4096 || type.length > 255) return null;
    final mimeType = type.split(';').first.trim().toLowerCase();
    if (!const {
      'text/plain',
      'text/html',
      'text/vtt',
      'application/x-subrip',
      'application/srt',
      'application/json',
    }.contains(mimeType)) {
      return null;
    }

    final Uri url;
    try {
      url = base == null
          ? PodcastUrlPolicy.parse(link)
          : PodcastUrlPolicy.validate(base.resolve(link));
    } on FormatException {
      return null;
    }
    final language = podcastText(value['language'], limit: 64);
    return PodcastTranscriptSource(
        url: url,
        mimeType: mimeType,
        language: language.isEmpty ? null : language);
  }
}

class PodcastEpisode {
  final String id;
  final String title;
  final String mediaUrl;
  final String mimeType;
  final String description;
  final int? durationSeconds;
  final int? lengthBytes;
  final DateTime? publishedAt;
  final List<PodcastTranscriptSource> transcripts;

  const PodcastEpisode({
    required this.id,
    required this.title,
    required this.mediaUrl,
    required this.mimeType,
    this.description = '',
    this.durationSeconds,
    this.lengthBytes,
    this.publishedAt,
    this.transcripts = const [],
  });

  bool get isVideo => isVideoMime(mimeType);

  PodcastEpisode withTranscripts(List<PodcastTranscriptSource> sources) =>
      PodcastEpisode(
        id: id,
        title: title,
        mediaUrl: mediaUrl,
        mimeType: mimeType,
        description: description,
        durationSeconds: durationSeconds,
        lengthBytes: lengthBytes,
        publishedAt: publishedAt,
        transcripts: sources,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'mediaUrl': mediaUrl,
        'mimeType': mimeType,
        'description': description,
        if (durationSeconds != null) 'durationSeconds': durationSeconds,
        if (lengthBytes != null) 'lengthBytes': lengthBytes,
        if (publishedAt != null) 'publishedAt': publishedAt!.toIso8601String(),
        if (transcripts.isNotEmpty)
          'transcripts': transcripts.map((source) => source.toJson()).toList(),
      };

  static PodcastEpisode? tryParse(Object? value) {
    if (value is! Map || !_validId(value['id'])) return null;
    final title = podcastText(value['title'], limit: 512);
    final url = _url(value['mediaUrl']);
    final rawMime = value['mimeType'];
    if (title.isEmpty || url == null || rawMime is! String) return null;
    final mime = _baseMime(rawMime);
    if (!isAudioMime(mime) && !isVideoMime(mime)) {
      return null;
    }
    final transcriptRows = value['transcripts'];
    return PodcastEpisode(
        id: value['id'] as String,
        title: title,
        mediaUrl: url,
        mimeType: mime,
        description: podcastText(value['description'], limit: 4096),
        durationSeconds: _positive(value['durationSeconds'], 7 * 86400),
        lengthBytes: _positive(value['lengthBytes'], 2 * 1024 * 1024 * 1024),
        publishedAt: _date(value['publishedAt']),
        transcripts: transcriptRows is List
            ? PodcastTranscriptSource.parseList(transcriptRows)
            : const []);
  }

  static String _baseMime(String value) =>
      value.split(';').first.trim().toLowerCase();

  static bool isAudioMime(String value) => const {
        'audio/*',
        'audio/mpeg',
        'audio/mp3',
        'audio/mp4',
        'audio/m4a',
        'audio/x-m4a',
        'audio/aac',
        'audio/aacp',
        'audio/ogg',
        'audio/opus',
        'audio/webm',
        'audio/wav',
        'audio/x-wav',
        'audio/flac',
        'audio/x-flac',
      }.contains(_baseMime(value));

  static bool isVideoMime(String value) => const {
        'video/*',
        'video/mp4',
        'video/x-m4v',
        'video/webm',
        'video/quicktime',
        'video/ogg',
        'video/mpeg',
        'video/mp2t',
        'video/x-matroska',
        'video/3gpp',
        'video/3gpp2',
      }.contains(_baseMime(value));
}

class PodcastFeed {
  final String id;
  final String feedUrl;
  final String title;
  final String description;
  final String author;
  final List<PodcastEpisode> episodes;
  final DateTime? updatedAt;
  final int refreshIntervalMinutes;
  final DateTime? retryAfter;
  final int refreshFailures;
  final String? refreshToken;

  const PodcastFeed({
    required this.id,
    required this.feedUrl,
    required this.title,
    required this.episodes,
    this.description = '',
    this.author = '',
    this.updatedAt,
    this.refreshIntervalMinutes = defaultPodcastRefreshMinutes,
    this.retryAfter,
    this.refreshFailures = 0,
    this.refreshToken,
  });

  DateTime? get nextRefreshAt {
    if (refreshIntervalMinutes == 0) return null;
    return retryAfter ??
        updatedAt?.add(Duration(minutes: refreshIntervalMinutes)) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  PodcastFeed withRefreshSchedule({
    required int minutes,
    DateTime? successfulAt,
    DateTime? retryAfter,
    int failures = 0,
    String? token,
  }) =>
      PodcastFeed(
        id: id,
        feedUrl: feedUrl,
        title: title,
        description: description,
        author: author,
        episodes: episodes,
        updatedAt: successfulAt ?? updatedAt,
        refreshIntervalMinutes: minutes,
        retryAfter: retryAfter,
        refreshFailures: failures,
        refreshToken: token,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'feedUrl': feedUrl,
        'title': title,
        'description': description,
        'author': author,
        'episodes': episodes.map((episode) => episode.toJson()).toList(),
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
        'refreshIntervalMinutes': refreshIntervalMinutes,
        if (retryAfter != null) 'retryAfter': retryAfter!.toIso8601String(),
        if (refreshFailures != 0) 'refreshFailures': refreshFailures,
        if (refreshToken != null) 'refreshToken': refreshToken,
      };

  static PodcastFeed? tryParse(Object? value) {
    if (value is! Map || !_validId(value['id'])) return null;
    final url = _url(value['feedUrl']);
    final title = podcastText(value['title'], limit: 512);
    final rows = value['episodes'];
    if (url == null || title.isEmpty || rows is! List || rows.length > 1000) {
      return null;
    }
    final episodes = <String, PodcastEpisode>{};
    for (final row in rows) {
      final episode = PodcastEpisode.tryParse(row);
      if (episode != null) episodes.putIfAbsent(episode.id, () => episode);
    }
    return PodcastFeed(
        id: value['id'] as String,
        feedUrl: url,
        title: title,
        description: podcastText(value['description'], limit: 4096),
        author: podcastText(value['author'], limit: 512),
        episodes: List.unmodifiable(episodes.values),
        updatedAt: _date(value['updatedAt']),
        refreshIntervalMinutes:
            podcastRefreshIntervals.contains(value['refreshIntervalMinutes']) &&
                    value['refreshIntervalMinutes'] is int
                ? value['refreshIntervalMinutes'] as int
                : defaultPodcastRefreshMinutes,
        retryAfter: _date(value['retryAfter']),
        refreshFailures: _positive(value['refreshFailures'], 8) ?? 0,
        refreshToken: value['refreshToken'] is String
            ? value['refreshToken'] as String
            : null);
  }
}

String podcastText(Object? value, {required int limit}) => value is String
    ? String.fromCharCodes(value
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
        .trim()
        .runes
        .take(limit))
    : '';

bool _validId(Object? value) =>
    value is String && RegExp(r'^[a-f0-9]{64}$').stringMatch(value) == value;

String? _url(Object? value) {
  if (value is! String) return null;
  try {
    return PodcastUrlPolicy.parse(value).toString();
  } catch (_) {
    return null;
  }
}

int? _positive(Object? value, int maximum) =>
    value is int && value > 0 && value <= maximum ? value : null;

DateTime? _date(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toUtc() : null;
