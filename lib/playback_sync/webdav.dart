import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import '../network/direct_http_client.dart';
import '../network/network_proxy.dart';
import '../network/reloadable_http_client.dart';

const _maximumBody = 8 * 1024 * 1024;
const _timeout = Duration(seconds: 8);
final _token = RegExp(r'^[A-Za-z0-9_-]+$');
final _strongEtag = RegExp(r'^"[\x21\x23-\x7e]+"$');

class PlaybackPairing {
  final String collectionId;
  final List<int> key;
  const PlaybackPairing._(this.collectionId, this.key);

  factory PlaybackPairing.create() {
    final random = Random.secure();
    return PlaybackPairing._(
        const Uuid().v4(), List<int>.generate(32, (_) => random.nextInt(256)));
  }

  factory PlaybackPairing.parse(String value) {
    final parts = value.trim().split('.');
    if (parts.length != 3 ||
        parts.first != 'v1' ||
        parts[1].length != 36 ||
        !_token.hasMatch(parts[1]) ||
        parts[2].length != 43 ||
        !_token.hasMatch(parts[2])) {
      throw const FormatException('Invalid pairing key');
    }
    final key = base64Url.decode(base64Url.normalize(parts[2]));
    return PlaybackPairing._(parts[1], key);
  }

  String encode() =>
      'v1.$collectionId.${base64UrlEncode(key).replaceAll('=', '')}';
}

class WebDavPlaybackConfig {
  final Uri directory;
  final String username;
  final String password;
  final PlaybackPairing pairing;

  WebDavPlaybackConfig(String url, this.username, this.password, this.pairing)
      : directory = _directory(url) {
    if (username.contains(':') ||
        username.length > 1024 ||
        password.length > 4096) {
      throw const FormatException('Invalid WebDAV credentials');
    }
  }

  static Uri _directory(String url) {
    final parsed = Uri.tryParse(url.trim());
    if (parsed == null ||
        parsed.scheme != 'https' ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        url.length > 4096) {
      throw const FormatException('Use an HTTPS WebDAV folder URL');
    }
    return parsed.path.endsWith('/')
        ? parsed
        : parsed.replace(path: '${parsed.path}/');
  }

  factory WebDavPlaybackConfig.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return WebDavPlaybackConfig(
        json['url'] as String,
        json['username'] as String,
        json['password'] as String,
        PlaybackPairing.parse(json['pairing'] as String));
  }

  String encode() => jsonEncode({
        'url': directory.toString(),
        'username': username,
        'password': password,
        'pairing': pairing.encode(),
      });
}

enum PlaybackSyncProblem implements Exception {
  connection,
  conditionalWrites,
  unreadable,
  busy,
}

typedef WebDavFile = ({String etag, List<int> bytes});

class PlaybackWebDav {
  final WebDavPlaybackConfig config;
  final HttpClient _client;

  PlaybackWebDav(this.config, {HttpClient? client})
      : _client = client ??
            ReloadableHttpClient(() {
              final direct = createDirectHttpClient();
              NetworkProxy.instance
                  .configureClient(direct, requireValidCertificate: true);
              return direct;
            }) {
    _client.connectionTimeout = _timeout;
  }

  static final _cipher = AesGcm.with256bits();

  Uri get _document => config.directory
      .resolve('videre-playback-${config.pairing.collectionId}.bin');

  List<int> get _aad =>
      utf8.encode('videre-playback-v1:${config.pairing.collectionId}');

  Future<List<int>> encrypt(List<int> plain) async {
    if (plain.length > _maximumBody - 29) {
      throw PlaybackSyncProblem.unreadable;
    }
    final box = await _cipher.encrypt(plain,
        secretKey: SecretKey(config.pairing.key), aad: _aad);
    return [1, ...box.concatenation()];
  }

  Future<List<int>> decrypt(List<int> bytes) async {
    if (bytes.length <= 29 || bytes.first != 1) {
      throw PlaybackSyncProblem.unreadable;
    }
    try {
      return await _cipher.decrypt(
        SecretBox.fromConcatenation(bytes.sublist(1),
            nonceLength: 12, macLength: 16),
        secretKey: SecretKey(config.pairing.key),
        aad: _aad,
      );
    } on SecretBoxAuthenticationError {
      throw PlaybackSyncProblem.unreadable;
    }
  }

  Future<T> _request<T>(
      String method, Uri uri, Future<T> Function(HttpClientResponse) handle,
      {String? etag, bool create = false, List<int>? bytes}) async {
    try {
      return await (() async {
        final request = await _client.openUrl(method, uri);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        if (config.username.isNotEmpty || config.password.isNotEmpty) {
          final credential = base64Encode(
              utf8.encode('${config.username}:${config.password}'));
          request.headers
              .set(HttpHeaders.authorizationHeader, 'Basic $credential');
        }
        if (create) request.headers.set(HttpHeaders.ifNoneMatchHeader, '*');
        if (etag != null) request.headers.set(HttpHeaders.ifMatchHeader, etag);
        if (bytes != null) {
          request.headers.contentType = ContentType.binary;
          request.contentLength = bytes.length;
          request.add(bytes);
        }
        return await handle(await request.close());
      })()
          .timeout(_timeout);
    } on PlaybackSyncProblem {
      rethrow;
    } catch (_) {
      throw PlaybackSyncProblem.connection;
    }
  }

  Future<WebDavFile?> _read(Uri uri) => _request('GET', uri, (response) async {
        if (response.statusCode == 404) {
          await response.listen((_) {}).cancel();
          return null;
        }
        if (response.statusCode != 200) throw PlaybackSyncProblem.connection;
        final etag = response.headers.value(HttpHeaders.etagHeader);
        if (etag == null || !_strongEtag.hasMatch(etag)) {
          throw PlaybackSyncProblem.conditionalWrites;
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > _maximumBody) {
            throw PlaybackSyncProblem.unreadable;
          }
          bytes.addAll(chunk);
        }
        return (etag: etag, bytes: bytes);
      });

  Future<int> _write(Uri uri, List<int> bytes, {String? etag}) =>
      _request('PUT', uri, (response) async {
        await response.listen((_) {}).cancel();
        return response.statusCode;
      }, etag: etag, create: etag == null, bytes: bytes);

  Future<WebDavFile?> read() => _read(_document);

  Future<bool> put(List<int> bytes, {String? etag}) async {
    final result = await _write(_document, bytes, etag: etag);
    if (result == HttpStatus.preconditionFailed) return false;
    if (result != 200 && result != 201 && result != 204) {
      throw PlaybackSyncProblem.connection;
    }
    return true;
  }

  /// Test preconditions on a disposable sibling of the playback document.
  Future<void> test() async {
    final uri =
        config.directory.resolve('videre-probe-${const Uuid().v4()}.bin');
    final first = [1, 2, 3];
    final second = [4, 5, 6];
    bool accepted(int status) =>
        status == 200 || status == 201 || status == 204;
    var created = false;
    try {
      created = accepted(await _write(uri, first));
      if (!created) throw PlaybackSyncProblem.connection;
      final start = await _read(uri);
      if (start == null ||
          await _write(uri, second) != HttpStatus.preconditionFailed ||
          await _write(uri, second, etag: '"videre-stale"') !=
              HttpStatus.preconditionFailed ||
          (await _read(uri))?.bytes.join(',') != first.join(',') ||
          !accepted(await _write(uri, second, etag: start.etag))) {
        throw PlaybackSyncProblem.conditionalWrites;
      }
      final changed = await _read(uri);
      if (changed == null ||
          changed.etag == start.etag ||
          changed.bytes.join(',') != second.join(',') ||
          await _write(uri, first, etag: start.etag) !=
              HttpStatus.preconditionFailed ||
          (await _read(uri))?.bytes.join(',') != second.join(',')) {
        throw PlaybackSyncProblem.conditionalWrites;
      }
    } finally {
      if (created) {
        await _request<void>('DELETE', uri, (response) async {
          await response.listen((_) {}).cancel();
        }).catchError((Object _) {});
      }
    }
  }

  void close() => _client.close(force: true);
}
