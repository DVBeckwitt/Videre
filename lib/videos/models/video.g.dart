// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'video.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_Video _$VideoFromJson(Map<String, dynamic> json) => _Video(
      videoId: json['videoId'] as String,
      viewCount: (json['viewCount'] as num?)?.toInt(),
      published: _parsePublished(json['published']),
      index: (json['index'] as num?)?.toInt(),
      indexId: json['indexId'] as String?,
      publishedText: json['publishedText'] as String?,
      isUpcoming: json['isUpcoming'] as bool?,
      premiereTimestamp: (json['premiereTimestamp'] as num?)?.toInt(),
      dashUrl: json['dashUrl'] as String?,
      description: json['description'] as String?,
      descriptionHtml: json['descriptionHtml'] as String?,
      keywords: (json['keywords'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toList() ??
          const [],
      likeCount: (json['likeCount'] as num?)?.toInt(),
      dislikeCount: (json['dislikeCount'] as num?)?.toInt(),
      paid: json['paid'] as bool?,
      premium: json['premium'] as bool?,
      isFamilyFriendly: json['isFamilyFriendly'] as bool?,
      allowedRegions: (json['allowedRegions'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toList() ??
          const [],
      genre: json['genre'] as String?,
      genreUrl: json['genreUrl'] as String?,
      authorThumbnails: (json['authorThumbnails'] as List<dynamic>?)
              ?.map((e) => ImageObject.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      subCountText: json['subCountText'] as String?,
      allowRatings: json['allowRatings'] as bool? ?? false,
      rating: (json['rating'] as num?)?.toDouble(),
      isListed: json['isListed'] as bool?,
      liveNow: json['liveNow'] as bool?,
      hlsUrl: json['hlsUrl'] as String?,
      adaptiveFormats: _parseAdaptiveFormats(json['adaptiveFormats']),
      formatStreams: _parseFormatStreams(json['formatStreams']),
      captions: (json['captions'] as List<dynamic>?)
              ?.map((e) => Caption.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      storyboards: json['storyboards'] == null
          ? const []
          : Storyboard.parseList(json['storyboards']),
      chapters: json['chapters'] == null
          ? const []
          : VideoChapter.parseList(json['chapters']),
      recommendedVideos: (json['recommendedVideos'] as List<dynamic>?)
              ?.map((e) => Video.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      title: json['title'] as String?,
      isShort: json['isShort'] == null ? false : _parseIsShort(json['isShort']),
      lengthSeconds: (json['lengthSeconds'] as num?)?.toInt(),
      author: json['author'] as String?,
      authorId: json['authorId'] as String?,
      authorUrl: json['authorUrl'] as String?,
      videoThumbnails: (json['videoThumbnails'] as List<dynamic>?)
              ?.map((e) => ImageObject.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      musicMetadata: json['musicMetadata'] == null
          ? null
          : MusicMetadata.fromJson(
              json['musicMetadata'] as Map<String, dynamic>),
      viewCountText: json['viewCountText'] as String?,
    );

Map<String, dynamic> _$VideoToJson(_Video instance) => <String, dynamic>{
      'videoId': instance.videoId,
      'viewCount': instance.viewCount,
      'published': instance.published,
      'index': instance.index,
      'indexId': instance.indexId,
      'publishedText': instance.publishedText,
      'isUpcoming': instance.isUpcoming,
      'premiereTimestamp': instance.premiereTimestamp,
      'dashUrl': instance.dashUrl,
      'description': instance.description,
      'descriptionHtml': instance.descriptionHtml,
      'keywords': instance.keywords,
      'likeCount': instance.likeCount,
      'dislikeCount': instance.dislikeCount,
      'paid': instance.paid,
      'premium': instance.premium,
      'isFamilyFriendly': instance.isFamilyFriendly,
      'allowedRegions': instance.allowedRegions,
      'genre': instance.genre,
      'genreUrl': instance.genreUrl,
      'authorThumbnails': instance.authorThumbnails,
      'subCountText': instance.subCountText,
      'allowRatings': instance.allowRatings,
      'rating': instance.rating,
      'isListed': instance.isListed,
      'liveNow': instance.liveNow,
      'hlsUrl': instance.hlsUrl,
      'adaptiveFormats': instance.adaptiveFormats,
      'formatStreams': instance.formatStreams,
      'captions': instance.captions,
      'storyboards': instance.storyboards,
      'chapters': VideoChapter.writeList(instance.chapters),
      'recommendedVideos': instance.recommendedVideos,
      'title': instance.title,
      'isShort': instance.isShort,
      'lengthSeconds': instance.lengthSeconds,
      'author': instance.author,
      'authorId': instance.authorId,
      'authorUrl': instance.authorUrl,
      'videoThumbnails': instance.videoThumbnails,
      'musicMetadata': instance.musicMetadata,
      'viewCountText': instance.viewCountText,
    };
