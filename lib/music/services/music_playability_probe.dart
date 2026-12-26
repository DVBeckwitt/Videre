import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../network/http_request_cancellation.dart';
import '../../network/media_companion.dart';
import '../../network/network_proxy.dart';
import '../../network/youtube_privacy.dart';
import '../../player/media_source.dart';
import '../../player/models/audio_stream_sources.dart';
import '../../player/models/music_audio_quality.dart';
import '../../player/models/music_startup_priority.dart';
import '../../player/watch_dash_manifest.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../videos/models/db/progress.dart' show musicHistoryPrivacyRevision;
import '../../videos/models/video.dart';

const _prefixLimit = 64 * 1024;
const _decoderPrefixLimit = 256 * 1024;
const _decoderChannel =
    MethodChannel('com.github.dvbeckwitt.videre/music_opening');
const _renditionDeadline = Duration(milliseconds: 1600);
const _renditionBudget = Duration(milliseconds: 4800);
final _range = RegExp(r'^bytes 0-([0-9]+)/([0-9]+|\*)$', caseSensitive: false);

enum _Container { mp4, webm }

/// Owned by one recommendation profile. Only probes with the same route,
/// session and proxy scope can reuse an idle transport.
final class MusicProbeClients {
  MusicProbeRoute? _route;

  MusicProbeRoute forScope(Object scope) {
    final route = _route;
    if (route != null && !route._closed && route._scope == scope) return route;
    close();
    return _route = MusicProbeRoute._(scope);
  }

  void close() {
    _route?._close();
    _route = null;
  }
}

/// Every active attempt has exclusive use of one client. Closing a stalled
/// rendition cannot abort the concurrent opening of another recording.
final class MusicProbeRoute {
  MusicProbeRoute._(this._scope);

  /// A cold connection needs time for the first response body. Keep later
  /// attempts short and share the same overall budget across all renditions.
  @visibleForTesting
  static int timeoutMilliseconds(int index, Duration elapsed,
      {bool slow = false}) {
    final first = slow ? 4200 : 2600;
    return (_renditionBudget - elapsed)
        .inMilliseconds
        .clamp(0, index == 0 ? first : _renditionDeadline.inMilliseconds);
  }

  final Object _scope;
  final _active = <HttpRequestCancellation>{};
  final _idle = <http.Client, Timer>{};
  final _changes = Listenable.merge([
    NetworkProxy.instance.changes,
    InstanceActivityPreferences.revision,
    musicHistoryPrivacyRevision,
    MusicStartupPriority.active,
  ]);
  bool _closed = false;
  bool get _empty => _active.isEmpty && _idle.isEmpty;

  http.Client _take(
      HttpRequestCancellation request, http.Client Function() open) {
    if (_closed ||
        MusicStartupPriority.active.value ||
        NetworkProxy.instance.isChanging) {
      throw const HttpRequestCancelled();
    }
    final client = _idle.isEmpty ? open() : _idle.keys.first;
    if (_empty) _changes.addListener(_close);
    _active.add(request);
    _idle.remove(client)?.cancel();
    return client;
  }

  void _finish(HttpRequestCancellation request, http.Client client,
      {required bool reusable}) {
    _active.remove(request);
    if (!_closed && reusable && _idle.length < 2) {
      _idle[client] = Timer(const Duration(seconds: 10), () {
        _idle.remove(client);
        client.close();
        if (_empty) _changes.removeListener(_close);
      });
    } else {
      client.close();
    }
    if (_empty && !_closed) _changes.removeListener(_close);
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    if (!_empty) _changes.removeListener(_close);
    for (final request in _active.toList()) {
      request.cancel();
    }
    for (final entry in _idle.entries) {
      entry.value.cancel();
      entry.key.close();
    }
    _idle.clear();
  }
}

/// Probe a bounded opening using the player's admitted rendition order.
Future<bool?> probeMusicRenditions(
  Video video,
  Server server, {
  required MusicStreamingQuality quality,
  required bool Function() isCurrent,
  MusicOpeningAdvice? advice,
  void Function(MusicAudioQuality)? onAudioOpening,
  void Function()? onSlowOpening,
  MusicProbeRoute? clients,
  Future<Uint8List?>? Function(String url)? sharedOpening,
  http.Client Function()? openClient,
  void Function()? onRouteFailure,
  void Function(bool transient)? onRouteFailureReason,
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
  final ordered = musicAudioOrder(audio, quality: quality, advice: advice);
  String? combinedType(String url) => video.formatStreams
      ?.where((format) => proxiedPlaybackMediaUrl(format.url, server) == url)
      .firstOrNull
      ?.type;
  final renditions = [
    for (final url in ordered)
      if (_format(audio[url]!.type) case final format?) (url, format),
  ];
  final combined = sources.combined.firstOrNull;
  final fallback = combined == null ? null : _format(combinedType(combined));
  final available = [
    ...renditions.take(2),
    if (combined != null && fallback != null) (combined, fallback),
  ];
  var conclusivelyBad = available.isNotEmpty;
  var routeFailed = false;
  void stopRoute(bool transient) {
    routeFailed = true;
    onRouteFailureReason?.call(transient);
    onRouteFailure?.call();
  }

  final elapsed = Stopwatch()..start();
  final slowRoute = clients != null &&
      !requireDecodedAudio &&
      quality == MusicStreamingQuality.auto &&
      advice?.slow == true;
  for (final (index, (url, format)) in available.indexed) {
    if (!isCurrent() || routeFailed) return null;
    // A stalled higher-quality opening must leave time to try the fallback.
    final milliseconds = switch (clients) {
      // With a single format there is no fallback to reserve time for.
      // A cold Android codec can need more than three seconds to initialize.
      _ when requireDecodedAudio && available.length == 1 =>
        (_renditionBudget - elapsed.elapsed)
            .inMilliseconds
            .clamp(0, _renditionBudget.inMilliseconds),
      _ when requireDecodedAudio =>
        ((_renditionBudget - elapsed.elapsed).inMilliseconds ~/
                (available.length - index))
            .clamp(0, 3000),
      null => _renditionDeadline.inMilliseconds,
      _ => MusicProbeRoute.timeoutMilliseconds(index, elapsed.elapsed,
          slow: slowRoute),
    };
    if (milliseconds == 0) return null;
    final parent = HttpRequestCancellation.current;
    final request = HttpRequestCancellation();
    final release = parent?.onCancel(request.cancel);
    final bool? result;
    var timedOut = false;
    try {
      result = await request
          .run(() => _probe(Uri.parse(url), format, server,
              isCurrent: () => !request.isCancelled && isCurrent(),
              sharedOpening: index == 0 && !requireDecodedAudio
                  ? sharedOpening?.call(url)
                  : null,
              clients: clients,
              openClient: openClient ?? () => _openClient(clients != null),
              requireDecodedAudio: requireDecodedAudio,
              onInstanceRetryAfter: onInstanceRetryAfter,
              onRouteFailure: stopRoute))
          .timeout(Duration(milliseconds: milliseconds), onTimeout: () {
        timedOut = true;
        request.cancel();
        return null;
      });
    } on HttpRequestCancelled {
      return null;
    } finally {
      release?.call();
    }
    if (index == 0 &&
        !routeFailed &&
        audio.containsKey(url) &&
        (timedOut || elapsed.elapsed >= _renditionDeadline) &&
        isCurrent()) {
      onSlowOpening?.call();
    }
    // The next request would have less than 600 ms to connect. Save that
    // attempt for a fresh check instead. Prompt rejections still fall back.
    if (slowRoute && index == 0 && timedOut) return null;
    if (result == true && isCurrent()) {
      if (audio[url] case final source?) {
        if (musicAudioQualityOf(source) case final verified?) {
          onAudioOpening?.call(verified);
        }
      }
      onDecodedRendition?.call(url);
      return true;
    }
    if (result == null) conclusivelyBad = false;
  }
  // Failure of a sample cannot establish an unprobed rendition is absent.
  if (!conclusivelyBad ||
      renditions.length != audio.length ||
      renditions.length > 2 ||
      sources.combined.length > (fallback == null ? 0 : 1)) {
    return null;
  }
  if (!requireDecodedAudio && quality == MusicStreamingQuality.auto) {
    // The foreground player can still try this admitted adaptive source.
    // Leave it unknown without fetching or verifying any manifest in Discover.
    final manifests = chocolateMooMusicManifestSources(video, server);
    if (manifests.hlsUrl != null || manifests.inlineDashManifest != null) {
      return null;
    }
  }
  return false;
}

http.Client _openClient(bool pooled) {
  final client = HttpClient()..autoUncompress = false;
  // dart:io can return a completed response's socket to the idle pool one
  // microtask later. Wait for it instead of racing it with another handshake.
  if (pooled) client.maxConnectionsPerHost = 1;
  return IOClient(client);
}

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
  required MusicProbeRoute? clients,
  required http.Client Function() openClient,
  required void Function(bool transient) onRouteFailure,
  required void Function(int status, String? header)? onInstanceRetryAfter,
  required bool requireDecodedAudio,
  required Future<Uint8List?>? sharedOpening,
}) async {
  if (!_admittedTarget(uri, server)) return null;
  final cancellation = HttpRequestCancellation.current!;
  if (sharedOpening != null) {
    final Uint8List? prefix;
    try {
      prefix = await sharedOpening;
    } on PlatformException catch (error) {
      if (!isCurrent()) return null;
      // A missing rendition may still have a working alternate. A route
      // refusal or transport failure must not trigger another request.
      if (error.code == 'MUSIC_PREFETCH_UPLOAD_UNAVAILABLE') return false;
      onRouteFailure(false);
      return null;
    }
    if (cancellation.isCancelled || !isCurrent()) return null;
    if (prefix != null) return _recognizeOpening(format, prefix);
  }
  final client = clients?._take(cancellation, openClient) ?? openClient();
  var reusable = false;
  void finish() {
    if (clients == null) {
      client.close();
    } else {
      clients._finish(cancellation, client,
          reusable: reusable && !cancellation.isCancelled && isCurrent());
    }
  }

  final release = cancellation.onCancel(finish);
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
          onRouteFailure(false);
          return null;
        }
        if (const {301, 302, 303, 307, 308}.contains(status)) {
          final location = response.headers['location'];
          if (location == null || location.length > 8192 || hop == 2) {
            return null;
          }
          final next = uri.resolve(location);
          if (!_admittedTarget(next, server, from: uri)) return null;
          // A StreamIterator starts listening only on its first moveNext.
          // Release this response before another hop on the same worker.
          if (clients != null) await response.stream.listen(null).cancel();
          uri = next;
          continue;
        }
        if (response.headers.containsKey('retry-after') ||
            const {401, 403, 407, 429, 502, 503, 504}.contains(status)) {
          onRouteFailure(
              retryAfter == null && const {502, 503, 504}.contains(status));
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
          if (end == null ||
              end >= count ||
              (range?.group(2) != '*' && (total == null || end >= total))) {
            return false;
          }
          count = end + 1;
          if (response.contentLength != null &&
              response.contentLength != count) {
            return false;
          }
        }
        final prefix = BytesBuilder(copy: false);
        var nextInspection = 1024;
        var attemptedBytes = 0;
        Future<bool> decode(Uint8List body) async {
          // Android receives only the prefix from the admitted route.
          attemptedBytes = body.length;
          return await _decoderChannel.invokeMethod<bool>('decode', body) ==
              true;
        }

        while (
            prefix.length < count && isCurrent() && await chunks.moveNext()) {
          final chunk = chunks.current;
          final remaining = count - prefix.length;
          if (clients != null && status == 206 && chunk.length > remaining) {
            return null;
          }
          prefix.add(
            chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
          );
          // Some servers ignore Range. Check for a usable opening without
          // waiting for the full prefix. Bound rescans on fragmented streams
          // and allow one early native decode before the final attempt.
          if (status == 200 &&
              attemptedBytes == 0 &&
              prefix.length >= nextInspection &&
              prefix.length < count) {
            if (!isCurrent()) return null;
            final sample = prefix.toBytes();
            if (_recognizeOpening(format, sample) == true &&
                (!requireDecodedAudio || await decode(sample))) {
              return isCurrent() ? true : null;
            }
            nextInspection = prefix.length * 2;
          }
        }
        if (!isCurrent() || (status == 206 && prefix.length != count)) {
          return null;
        }
        // Only read to EOF for a validated, bounded range. A server that
        // ignores Range may stream an entire song and must be cut off.
        if (clients != null && status == 206 && response.persistentConnection) {
          if (await chunks.moveNext() || !isCurrent()) return null;
          reusable = true;
        }
        final body = prefix.takeBytes();
        if (requireDecodedAudio) {
          if (body.length <= attemptedBytes || !isCurrent()) return null;
          return await decode(body) && isCurrent() ? true : null;
        }
        return _recognizeOpening(format, body);
      } finally {
        unawaited(chunks.cancel());
      }
    }
  } on http.ClientException {
    if (isCurrent()) onRouteFailure(true);
    return null;
  } on IOException {
    if (isCurrent()) onRouteFailure(true);
    return null;
  } on FormatException {
    return null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  } finally {
    release();
    if (!cancellation.isCancelled) finish();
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

bool? _recognizeOpening(_Container format, Uint8List body) {
  // The initialization/first block may sit past our byte limit.
  final recognizable = switch (format) {
    _Container.mp4 => _mp4Opening(body),
    _Container.webm => _webmOpening(body),
  };
  return recognizable ? true : null;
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
