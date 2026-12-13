// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'adaptive_format.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

AdaptiveFormat _$AdaptiveFormatFromJson(Map<String, dynamic> json) =>
    AdaptiveFormat(
      json['index'] as String?,
      parseStreamNumber(json['bitrate']),
      json['init'] as String?,
      json['url'] as String,
      parseStreamItag(json['itag']),
      json['type'] as String,
      parseStreamNumber(json['clen']),
      parseStreamNumber(json['lmt']),
      json['projectionType'] as String?,
      json['container'] as String?,
      json['encoding'] as String?,
      json['qualityLabel'] as String?,
      json['resolution'] as String?,
      size: _parseSize(json['size']),
      fps: _parseFps(json['fps']),
      audioTrack: AudioTrack.fromJson(json['audioTrack']),
    );

Map<String, dynamic> _$AdaptiveFormatToJson(AdaptiveFormat instance) =>
    <String, dynamic>{
      'index': instance.index,
      'bitrate': instance.bitrate,
      'init': instance.init,
      'url': instance.url,
      'itag': instance.itag,
      'type': instance.type,
      'clen': instance.clen,
      'lmt': instance.lmt,
      'projectionType': instance.projectionType,
      'container': instance.container,
      'encoding': instance.encoding,
      'qualityLabel': instance.qualityLabel,
      'resolution': instance.resolution,
      'size': instance.size,
      'fps': instance.fps,
      'audioTrack': instance.audioTrack?.toJson(),
    };
