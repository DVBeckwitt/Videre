import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../network/http_request_cancellation.dart';
import '../../network/media_companion.dart';
import '../../network/youtube_privacy.dart';
import '../../player/media_source.dart';
import '../../player/models/audio_stream_sources.dart';
import '../../player/models/music_audio_quality.dart';
import '../../settings/models/db/server.dart';
import '../../videos/models/video.dart';

const _prefixLimit = 64 * 1024;
const _decoderPrefixLimit = 256 * 1024;
const _decoderChannel =
    MethodChannel('com.github.dvbeckwitt.videre/music_opening');
const _renditionDeadline = Duration(milliseconds: 1600);
const _decodedRenditionBudget = Duration(milliseconds: 4800);
final _range = RegExp(r'^bytes 0-([0-9]+)/([0-9]+)$');

enum _Container { mp4, webm }

/// Probe a bounded opening using the player's admitted rendition order.
Future<bool?> probeMusicRenditions(
  Video video,
  Server server, {
  required MusicStreamingQuality quality,
  required bool Function() isCurrent,
  http.Client Function()? openClient,
  void Function()? onRouteFailure,
  void Function(int status, String? header)? onInstanceRetryAfter,
  void Function(String url)? onDecodedRendition,
}) async {
  final requireDecodedAudio = onDecodedRendition != null;
  final sources = collectAudioStreamSources(
    video,
    (url) => proxiedPlaybackMediaUrl(url, server),
    music: true,
  );
  final audio = sources.adaptive;
  final ordered = quality == MusicStreamingQuality.dataSaver
      ? audio.entries.toList().reversed
      : audio.entries;
  String? combinedType(String url) => video.formatStreams
      ?.where((format) => proxiedPlaybackMediaUrl(format.url, server) == url)
      .firstOrNull
      ?.type;
  final renditions = [
    for (final entry in ordered)
      if (_format(entry.value.type) case final format?) (entry.key, format),
  ];
  final combined = sources.combined.firstOrNull;
  final fallback = combined == null ? null : _format(combinedType(combined));
  final available = [
    ...renditions.take(2),
    if (combined != null && fallback != null) (combined, fallback),
  ];
  var conclusivelyBad = available.isNotEmpty;
  var routeFailed = false;
  void stopRoute() {
    routeFailed = true;
    onRouteFailure?.call();
  }

  final elapsed = Stopwatch()..start();
  for (final (index, (url, format)) in available.indexed) {
    if (!isCurrent() || routeFailed) return null;
    // A stalled higher-quality opening must leave time to try the fallback.
    final milliseconds = requireDecodedAudio
        ? ((_decodedRenditionBudget - elapsed.elapsed).inMilliseconds ~/
                (available.length - index))
            .clamp(0, 3000)
        : _renditionDeadline.inMilliseconds;
    if (milliseconds == 0) return null;
    final parent = HttpRequestCancellation.current;
    final request = HttpRequestCancellation();
    final release = parent?.onCancel(request.cancel);
    final bool? result;
    try {
      result = await request
          .run(() => _probe(Uri.parse(url), format, server,
              isCurrent: () => !request.isCancelled && isCurrent(),
              openClient: openClient ?? _openClient,
              requireDecodedAudio: requireDecodedAudio,
              onInstanceRetryAfter: onInstanceRetryAfter,
              onRouteFailure: stopRoute))
          .timeout(Duration(milliseconds: milliseconds), onTimeout: () {
        request.cancel();
        return null;
      });
    } on HttpRequestCancelled {
      return null;
    } finally {
      release?.call();
    }
    if (result == true && isCurrent()) {
      onDecodedRendition?.call(url);
      return true;
    }
    if (result == null) conclusivelyBad = false;
  }
  // Failure of a sample cannot establish an unprobed rendition is absent.
  return conclusivelyBad &&
          renditions.length == audio.length &&
          renditions.length <= 2 &&
          sources.combined.length <= (fallback == null ? 0 : 1)
      ? false
      : null;
}

http.Client _openClient() => IOClient(HttpClient()..autoUncompress = false);

_Container? _format(String? type) {
  final mime = type?.split(';').first.trim().toLowerCase();
  return switch (mime) {
    'audio/mp4' || 'audio/m4a' || 'video/mp4' => _Container.mp4,
    'audio/webm' || 'video/webm' => _Container.webm,
    _ => null,
  };
}

bool _admittedTarget(Uri uri, Server server, {Uri? from}) {
  if (uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      uri.host.isEmpty ||
      !const {'http', 'https'}.contains(uri.scheme) ||
      isOfficialYoutubeUrl(uri) ||
      isMediaCompanionAccountRoute(uri)) {
    return false;
  }
  final path = uri.path.toLowerCase();
  final progressive = !path.contains('/api/manifest/') &&
      (uri.pathSegments.contains('videoplayback') ||
          const ['.m4a', '.mp4', '.webm'].any(path.endsWith));
  if (!progressive) return false;
  final selected = Uri.parse(server.url);
  if (sameMediaOrigin(uri, selected)) {
    final prefix = selected.path.replaceFirst(RegExp(r'/+$'), '');
    return (prefix.isEmpty || uri.path.startsWith('$prefix/')) &&
        (from == null || sameMediaOrigin(from, selected));
  }
  return !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      (from == null ||
          sameMediaOrigin(from, selected) ||
          sameMediaOrigin(from, uri)) &&
      allowsMediaCompanion(server, uri);
}

Future<bool?> _probe(
  Uri uri,
  _Container format,
  Server server, {
  required bool Function() isCurrent,
  required http.Client Function() openClient,
  required void Function() onRouteFailure,
  required void Function(int status, String? header)? onInstanceRetryAfter,
  required bool requireDecodedAudio,
}) async {
  if (!_admittedTarget(uri, server)) return null;
  final client = openClient();
  final cancellation = HttpRequestCancellation.current;
  final release = cancellation?.onCancel(client.close);
  try {
    // Each redirect is a new request. Arbitrary account headers stay on the
    // instance, and a login/permission response cannot dispatch navigation.
    for (var hop = 0; hop <= 2 && isCurrent(); hop++) {
      final request = http.Request('GET', uri)..followRedirects = false;
      if (sameMediaOrigin(uri, Uri.parse(server.url))) {
        request.headers.addAll(
          mediaHeaders(server, uri.toString()) ?? const {},
        );
      }
      final limit = requireDecodedAudio ? _decoderPrefixLimit : _prefixLimit;
      request.headers['range'] = 'bytes=0-${limit - 1}';
      request.headers['accept-encoding'] = 'identity';
      final response = await client.send(request);
      final chunks = StreamIterator(response.stream);
      try {
        if (!isCurrent()) return null;
        final status = response.statusCode;
        final retryAfter = response.headers['retry-after'];
        if ((status == 429 || retryAfter != null) &&
            onInstanceRetryAfter != null) {
          // A companion's delay does not apply to the selected instance.
          if (sameMediaOrigin(uri, Uri.parse(server.url))) {
            onInstanceRetryAfter(status, retryAfter);
          }
          onRouteFailure();
          return null;
        }
        if (const {301, 302, 303, 307, 308}.contains(status)) {
          final location = response.headers['location'];
          if (location == null || location.length > 8192 || hop == 2) {
            return null;
          }
          final next = uri.resolve(location);
          if (!_admittedTarget(next, server, from: uri)) return null;
          uri = next;
          continue;
        }
        if (response.headers.containsKey('retry-after') ||
            const {401, 403, 407, 429, 502, 503, 504}.contains(status)) {
          onRouteFailure();
          return null;
        }
        if (status == 404 || status == 410) return false;
        if (status != 200 && status != 206) return null;
        final mime = response.headers['content-type']
            ?.split(';')
            .first
            .trim()
            .toLowerCase();
        final encoding = response.headers['content-encoding']?.toLowerCase();
        if (encoding != null && encoding != 'identity') return null;
        if (mime == 'text/html' || mime == 'application/xhtml+xml') {
          return false;
        }
        if (mime != null &&
            mime != 'application/octet-stream' &&
            _format(mime) != format) {
          return null;
        }
        var count = limit;
        if (status == 206) {
          final range = _range.firstMatch(
            response.headers['content-range'] ?? '',
          );
          final end = int.tryParse(range?.group(1) ?? '');
          final total = int.tryParse(range?.group(2) ?? '');
          if (end == null || total == null || end >= total || end >= count) {
            return false;
          }
          count = end + 1;
          if (response.contentLength != null &&
              response.contentLength != count) {
            return false;
          }
        }
        final prefix = BytesBuilder(copy: false);
        while (
            prefix.length < count && isCurrent() && await chunks.moveNext()) {
          final chunk = chunks.current;
          final remaining = count - prefix.length;
          prefix.add(
            chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
          );
        }
        if (!isCurrent() || (status == 206 && prefix.length != count)) {
          return null;
        }
        final body = prefix.takeBytes();
        if (requireDecodedAudio) {
          if (body.isEmpty || !isCurrent()) return null;
          // Android receives bytes only. All network access stays on the
          // admitted playback route above, including redirects and headers.
          final decoded =
              await _decoderChannel.invokeMethod<bool>('decode', body);
          return isCurrent() && decoded == true ? true : null;
        }
        final recognizable = switch (format) {
          _Container.mp4 => _mp4Opening(body),
          _Container.webm => _webmOpening(body),
        };
        // The initialization/first block may sit past our byte limit.
        return recognizable ? true : null;
      } finally {
        unawaited(chunks.cancel());
      }
    }
  } on http.ClientException {
    if (isCurrent()) onRouteFailure();
    return null;
  } on IOException {
    if (isCurrent()) onRouteFailure();
    return null;
  } on FormatException {
    return null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  } finally {
    release?.call();
    client.close();
  }
  return null;
}

typedef _Box = ({int id, int data, int end, bool complete});

Iterable<_Box> _mp4Boxes(ByteData bytes, int offset, int limit) sync* {
  while (offset + 8 <= limit) {
    final length = bytes.getUint32(offset);
    final id = bytes.getUint32(offset + 4);
    final header = length == 1 ? 16 : 8;
    if (offset + header > limit) return;
    final size = switch (length) {
      0 => limit - offset,
      1 => bytes.getUint64(offset + 8),
      _ => length,
    };
    if (size < header) return;
    final data = offset + header;
    final complete = size <= limit - offset;
    final end = complete ? offset + size : limit;
    yield (id: id, data: data, end: end, complete: complete);
    offset = end;
  }
}

bool _mp4Opening(Uint8List body) {
  final bytes = ByteData.sublistView(body);
  final root = _mp4Boxes(bytes, 0, body.length).toList();
  if (root.firstOrNull?.id != 0x66747970 || // ftyp
      !root.any((box) => box.id == 0x6d646174 && box.end - box.data >= 128)) {
    return false;
  }
  Iterable<_Box> inside(_Box box) => _mp4Boxes(bytes, box.data, box.end);
  final media = root
      .where((box) => box.id == 0x6d6f6f76 && box.complete) // moov
      .expand(inside)
      .where((box) => box.id == 0x7472616b) // trak
      .expand(inside)
      .where((box) => box.id == 0x6d646961); // mdia
  for (final track in media) {
    final children = inside(track).toList();
    final handlers = children.where(
      (box) =>
          box.id == 0x68646c72 && // hdlr
          box.end - box.data >= 12 &&
          bytes.getUint32(box.data + 8) == 0x736f756e,
    ); // soun
    if (handlers.isEmpty) continue;
    final samples = children
        .where((box) => box.id == 0x6d696e66) // minf
        .expand(inside)
        .where((box) => box.id == 0x7374626c) // stbl
        .expand(inside)
        .where((box) => box.id == 0x73747364); // stsd
    for (final sample in samples) {
      if (_mp4Boxes(bytes, sample.data + 8, sample.end).any(
        (box) =>
            box.id == 0x6d703461 && box.complete && box.end - box.data >= 28,
      )) {
        return true; // mp4a
      }
    }
  }
  return false;
}

Iterable<_Box> _ebmlElements(Uint8List bytes, int offset, int limit) sync* {
  while (offset < limit) {
    final (id, idSize) = _ebmlNumber(bytes, offset, limit, keepMarker: true);
    final (size, sizeLength) = _ebmlNumber(bytes, offset + idSize, limit);
    if (idSize == 0 || sizeLength == 0) return;
    final data = offset + idSize + sizeLength;
    final unknown = size == (1 << (7 * sizeLength)) - 1;
    final complete = !unknown && size <= limit - data;
    final end = complete ? data + size : limit;
    yield (id: id, data: data, end: end, complete: complete);
    offset = end;
  }
}

(int, int) _ebmlNumber(
  Uint8List bytes,
  int offset,
  int limit, {
  bool keepMarker = false,
}) {
  if (offset >= limit || bytes[offset] == 0) return (0, 0);
  var length = 1;
  var marker = 0x80;
  while (bytes[offset] & marker == 0) {
    length++;
    marker >>= 1;
  }
  if (length > (keepMarker ? 4 : 8) || offset + length > limit) return (0, 0);
  var value = keepMarker ? bytes[offset] : bytes[offset] & (marker - 1);
  for (var index = offset + 1; index < offset + length; index++) {
    value = (value << 8) | bytes[index];
  }
  return (value, length);
}

bool _webmOpening(Uint8List body) {
  final root = _ebmlElements(body, 0, body.length).toList();
  if (root.firstOrNull?.id != 0x1a45dfa3) return false;
  Iterable<_Box> inside(_Box element) =>
      _ebmlElements(body, element.data, element.end);
  final children =
      root.where((element) => element.id == 0x18538067).expand(inside).toList();
  final tracks = children
      .where((element) => element.id == 0x1654ae6b)
      .expand(inside)
      .where((element) => element.id == 0xae);
  final audio = <int>{};
  for (final track in tracks) {
    final fields = {for (final field in inside(track)) field.id: field};
    final type = fields[0x83];
    final codec = fields[0x86];
    final number = fields[0xd7];
    if (type == null ||
        type.end - type.data != 1 ||
        body[type.data] != 2 ||
        codec == null ||
        codec.end - codec.data > 12 ||
        number == null ||
        number.end - number.data != 1) {
      continue;
    }
    final name = String.fromCharCodes(body.sublist(codec.data, codec.end));
    if (name == 'A_OPUS' || name == 'A_VORBIS') audio.add(body[number.data]);
  }
  return children
      .where((element) => element.id == 0x1f43b675)
      .expand(inside)
      .any((element) {
    if (element.id != 0xa3 ||
        !element.complete ||
        element.end - element.data <= 8) {
      return false;
    }
    final (track, length) = _ebmlNumber(body, element.data, element.end);
    return length > 0 && audio.contains(track);
  });
}
