import 'package:flutter/foundation.dart';

import '../network/media_companion.dart';
import '../network/nerdvpn_origin.dart';
import '../network/youtube_privacy.dart';
import '../settings/models/db/server.dart';

bool sameMediaOrigin(Uri left, Uri right) =>
    left.scheme.toLowerCase() == right.scheme.toLowerCase() &&
    left.host.toLowerCase() == right.host.toLowerCase() &&
    left.port == right.port;

bool isMediaSliceParameter(String name) => const {
      'range',
      'sq',
      'segment',
      'segment_index',
      'start',
      'end',
    }.contains(name.toLowerCase());

final _rawMimePair = RegExp(r'/mime/(\w+)/(\w+)');

Map<String, List<String>>? mediaPlaybackParameters(Uri? uri,
    {bool includePlaybackPath = false}) {
  if (uri == null) return null;
  try {
    final query = uri.queryParametersAll;
    if (!includePlaybackPath || !uri.pathSegments.contains('videoplayback')) {
      return query;
    }
    // Invidious also accepts /videoplayback/key/value. It pairs a raw
    // mime/audio/mp4 as one value, just like mime/audio%2Fmp4.
    final path = uri.path.replaceAllMapped(
        _rawMimePair, (match) => '/mime/${match[1]}%2F${match[2]}');
    final fields = path.split('/').map(Uri.decodeComponent).toList();
    final start = fields.indexOf('videoplayback') + 1;
    if (start == 0 || start >= fields.length) return query;
    final parameters =
        query.map((key, values) => MapEntry(key, values.toList()));
    for (int index = start; index < fields.length; index += 2) {
      final key = fields[index];
      parameters
          .putIfAbsent(key, () => [])
          .add(index + 1 < fields.length ? fields[index + 1] : '');
    }
    return parameters;
  } on FormatException {
    return null;
  }
}

String? parseMediaUrl(String? value) {
  final url = value?.trim();
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null ||
      uri.userInfo.isNotEmpty ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  // Validation must not reserialize a signed media query.
  return url;
}

String? validatedMediaUrl(String? value, Server server) {
  final url = parseMediaUrl(value);
  final uri = url == null ? null : Uri.parse(url);
  final serverUri = Uri.tryParse(server.url);
  if (uri == null || serverUri == null) return null;
  if (sameMediaOrigin(uri, serverUri)) return url;
  return null;
}

/// Resolves an instance's relative media reference without parsing its signed
/// query into a map. Relative references cannot select an authority, an account
/// endpoint or a different installation sharing the same reverse proxy.
String? resolveMediaReference(String? value, Server server) {
  final raw = value?.trim();
  if (raw == null || raw.isEmpty || raw.contains(r'\')) return null;
  final ref = Uri.tryParse(raw);
  if (ref == null) return null;
  if (ref.hasScheme) {
    final url = parseMediaUrl(raw);
    try {
      return url != null && !isMediaCompanionAccountRoute(ref) ? url : null;
    } on FormatException {
      return null;
    }
  }
  final base = Uri.tryParse(server.url);
  if (base == null ||
      !const {'http', 'https'}.contains(base.scheme) ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment ||
      isOfficialYoutubeHost(base.host) ||
      ref.hasAuthority ||
      ref.hasFragment ||
      ref.path.isEmpty) {
    return null;
  }
  // Validate the original path before Uri normalizes dot segments. Restrict
  // new relative openings to Invidious playback endpoints.
  final query = raw.indexOf('?');
  final path = query < 0 ? raw : raw.substring(0, query);
  final prefix = base.path.replaceFirst(RegExp(r'/+$'), '');
  final fullPath = path.startsWith('/') ? path : '$prefix/$path';
  if (!fullPath.startsWith('$prefix/')) return null;
  final endpoint = fullPath.substring(prefix.length);
  if (endpoint != '/videoplayback' &&
      !endpoint.startsWith('/videoplayback/') &&
      !endpoint.startsWith('/api/manifest/')) {
    return null;
  }
  try {
    final decoded = Uri.decodeComponent(fullPath);
    if (RegExp(r'[\x00-\x1f\x7f\\]').hasMatch(decoded) ||
        RegExp(r'%(?:2e|2f|5c|25)', caseSensitive: false).hasMatch(decoded) ||
        decoded.split('/').any((part) => part == '.' || part == '..') ||
        isMediaCompanionAccountRoute(Uri(path: decoded))) {
      return null;
    }
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
  return '${base.origin}$fullPath${query < 0 ? '' : raw.substring(query)}';
}

/// Alternate recordings use progressive audio on the selected instance only.
/// A companion grant or a rewrite of a Googlevideo URL cannot admit a match.
String? alternateMusicAudioUrl(String candidate, Server server) {
  final base = Uri.tryParse(server.url);
  final raw = candidate.trim();
  final reference = Uri.tryParse(raw);
  if (base == null ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasFragment ||
      base.hasQuery ||
      isOfficialYoutubeHost(base.host) ||
      raw.isEmpty ||
      raw.contains(r'\') ||
      reference == null ||
      reference.path.isEmpty ||
      reference.hasFragment) {
    return null;
  }
  final url = resolveMediaReference(raw, server);
  if (url == null) return null;
  // The onion API can advertise its own public media path. Keep the signed
  // path and query but send the request only to the chosen onion account.
  final admitted = validatedMediaUrl(
      isNerdVpnOnionUrl(server.url) && isNerdVpnPublicUrl(url)
          ? proxyMediaUrl(url, server)
          : url,
      server);
  if (admitted == null) return null;
  final uri = Uri.parse(admitted);
  final path = uri.path.toLowerCase();
  if (path.isEmpty ||
      path == '/' ||
      path.contains('/api/manifest/') ||
      path.endsWith('.mpd') ||
      path.endsWith('.m3u') ||
      path.endsWith('.m3u8') ||
      isMediaCompanionAccountRoute(uri)) {
    return null;
  }
  return admitted;
}

/// Only Android's native playback transport enforces media companion consent.
String? validatedPlaybackMediaUrl(String? value, Server server) {
  final selected = validatedMediaUrl(value, server);
  if (selected != null) return selected;
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
  final url = parseMediaUrl(value);
  return url != null && allowsMediaCompanion(server, Uri.parse(url))
      ? url
      : null;
}

String? proxiedPlaybackMediaUrl(String? value, Server server,
    {bool adaptive = false, void Function()? onBlockedMediaOrigin}) {
  final url = resolveMediaReference(value, server);
  if (url == null) return null;
  final native = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final target = Uri.parse(url);
  if (native && allowsMediaCompanion(server, target)) {
    // The companion supplied the signed address. Instance proxy query
    // parameters belong only to the selected frontend.
    return url;
  }
  final proxied =
      validatedMediaUrl(proxyMediaUrl(url, server, adaptive: adaptive), server);
  if (proxied == null &&
      native &&
      onBlockedMediaOrigin != null &&
      isMediaCompanionEligibleServer(server) &&
      parseMediaCompanionOrigin(target.origin) != null) {
    onBlockedMediaOrigin();
  }
  return proxied;
}

Map<String, String>? mediaHeaders(Server server, String url) {
  final headers = server.headersForUrl(url);
  return headers == null || headers.isEmpty ? null : headers;
}

String proxyMediaUrl(String url, Server server, {bool adaptive = false}) {
  final source = Uri.parse(url);
  final target = Uri.tryParse(server.url);
  // NerdVPN sometimes advertises its public media origin from its onion API.
  // Keep already-proxied media on the chosen endpoint and its own credentials.
  if (target != null &&
      isNerdVpnUrl(url) &&
      isNerdVpnUrl(server.url) &&
      (target.path.isEmpty || target.path == '/') &&
      !target.hasQuery &&
      !target.hasFragment &&
      !sameMediaOrigin(source, target) &&
      !source.pathSegments.any((part) => part == '.' || part == '..') &&
      (source.path == '/videoplayback' ||
          source.path.startsWith('/videoplayback/') ||
          source.path.startsWith('/api/manifest/dash/id/') ||
          source.path.startsWith('/api/manifest/hls_playlist/') ||
          source.path.startsWith('/api/manifest/hls_variant/'))) {
    final pathStart = url.indexOf('/', url.indexOf('://') + 3);
    url = '${target.origin}${url.substring(pathStart)}';
  }
  if (adaptive) {
    return _withMediaParameter(url, 'local', 'true');
  }
  final host = source.host.toLowerCase();
  if (host != 'googlevideo.com' && !host.endsWith('.googlevideo.com')) {
    return url;
  }
  if ((source.scheme != 'https' || source.port != 443) &&
      (source.scheme != 'http' || source.port != 80)) {
    return url;
  }
  if (target == null ||
      (target.scheme != 'http' && target.scheme != 'https') ||
      target.host.isEmpty) {
    return url;
  }
  if (sameMediaOrigin(source, target)) return url;
  final prefix = target.path.endsWith('/')
      ? target.path.substring(0, target.path.length - 1)
      : target.path;
  // Invidious's media proxy needs the original Googlevideo host. Preserve the
  // signed query's spelling, ordering and repeated fields instead of decoding
  // and re-encoding the complete query through queryParametersAll.
  final fragmentStart = url.indexOf('#');
  final query = source.hasQuery
      ? url.substring(
          url.indexOf('?') + 1, fragmentStart < 0 ? url.length : fragmentStart)
      : '';
  final proxied = Uri(
    scheme: target.scheme,
    userInfo: target.userInfo,
    host: target.host,
    port: target.hasPort ? target.port : null,
    path: '$prefix${source.path}',
  ).toString();
  return _withMediaParameter(
      '$proxied${source.hasQuery ? '?$query' : ''}'
          '${fragmentStart < 0 ? '' : url.substring(fragmentStart)}',
      'host',
      host);
}

String _withMediaParameter(String url, String name, String value) {
  final fragmentStart = url.indexOf('#');
  final fragment = fragmentStart < 0 ? '' : url.substring(fragmentStart);
  final base = fragmentStart < 0 ? url : url.substring(0, fragmentStart);
  final queryStart = base.indexOf('?');
  final query = queryStart < 0 ? '' : base.substring(queryStart + 1);
  final fields = query.isEmpty ? <String>[] : query.split('&');
  fields.removeWhere((field) {
    try {
      return Uri.decodeQueryComponent(field.split('=').first) == name;
    } on FormatException {
      return false;
    }
  });
  fields.add('$name=${Uri.encodeQueryComponent(value)}');
  return '${queryStart < 0 ? base : base.substring(0, queryStart)}'
      '?${fields.join('&')}$fragment';
}
