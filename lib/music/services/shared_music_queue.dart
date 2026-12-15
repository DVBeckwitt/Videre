import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'shared_music_queue_page.dart';

typedef SharedQueueSong<T> = ({String id, String title, String artist, T item});
typedef GuestSongSearch<T> = Future<List<SharedQueueSong<T>>> Function(
    String query, bool Function() current);
typedef GuestSongResolve<T, R> = Future<R?> Function(
    T candidate, bool Function() current);

bool _localAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  return address.isLoopback ||
      bytes.length == 4 &&
          (bytes[0] == 10 ||
              bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
              bytes[0] == 192 && bytes[1] == 168 ||
              bytes[0] == 169 && bytes[1] == 254);
}

Future<List<InternetAddress>> sharedMusicQueueAddresses() async =>
    (await NetworkInterface.list(type: InternetAddressType.IPv4))
        .expand((interface) => interface.addresses)
        .where((address) => !address.isLoopback && _localAddress(address))
        .toList();

class SharedQueueGuest<T> {
  final int number;
  final Map<String, T> _candidates = {};
  final Map<String, ({String candidate, Future<int> result})> _requests = {};
  Duration? _lastSearch;

  SharedQueueGuest._(this.number);
}

/// An explicitly bound, independent browser server. Browser input can select
/// only candidates that this host has previously returned for that guest.
class SharedMusicQueue<T extends Object, R extends Object> {
  static const invitationDuration = Duration(minutes: 10);
  static const _maxGuests = 12;
  static const _maxRequestsPerGuest = 128;
  static final _random = Random.secure();
  static final _requestId = RegExp(r'^[A-Za-z0-9_-]{16,64}$');

  final HttpServer _server;
  final bool Function() _isCurrent;
  final GuestSongSearch<T> _search;
  final GuestSongResolve<T, R> _resolve;
  final Future<bool> Function(R) _append;
  final _changes = StreamController<void>.broadcast(sync: true);
  final _clock = Stopwatch()..start();
  final _guests = <String, SharedQueueGuest<T>>{};
  final _joinAttempts = <Duration>[];
  late final Timer _expiry;
  int _guestNumber = 0;
  int _httpRequests = 0;
  int _pendingAdds = 0;
  bool _searching = false;
  bool _closed = false;
  Future<void> _addTail = Future<void>.value();

  final String code = _random.nextInt(100000000).toString().padLeft(8, '0');
  final String _invitation = _secret();

  SharedMusicQueue._(this._server, this._isCurrent, this._search, this._resolve,
      this._append) {
    _server.idleTimeout = const Duration(seconds: 15);
    _server.listen(_handle);
    _expiry = Timer(invitationDuration, () => _changes.add(null));
  }

  String get address => 'http://${_server.address.address}:${_server.port}';
  String get invitation => '$address/#$_invitation';
  bool get invitationExpired => _clock.elapsed >= invitationDuration;
  bool get active => !_closed && _isCurrent();
  Iterable<SharedQueueGuest<T>> get guests => _guests.values;
  Stream<void> get changes => _changes.stream;

  static String _secret() => base64Url
      .encode(List.generate(24, (_) => _random.nextInt(256)))
      .replaceAll('=', '');

  static Future<SharedMusicQueue<T, R>>
      start<T extends Object, R extends Object>({
    required InternetAddress address,
    required bool Function() isCurrent,
    required GuestSongSearch<T> search,
    required GuestSongResolve<T, R> resolve,
    required Future<bool> Function(R) append,
  }) async {
    if (address.type != InternetAddressType.IPv4 || !_localAddress(address)) {
      throw ArgumentError.value(address, 'address', 'Use a local IPv4 address');
    }
    final server = await HttpServer.bind(address, 0);
    return SharedMusicQueue<T, R>._(server, isCurrent, search, resolve, append);
  }

  void revoke(SharedQueueGuest<T> guest) {
    if (_closed) return;
    _guests.removeWhere((_, entry) => identical(entry, guest));
    _changes.add(null);
  }

  Future<void> end() async {
    if (_closed) return;
    _closed = true;
    _expiry.cancel();
    _guests.clear();
    _changes.add(null);
    unawaited(_changes.close());
    await _server.close(force: true);
  }

  Future<Map<String, dynamic>> _readBody(HttpRequest request) async {
    if (request.headers.contentType?.mimeType != 'application/json' ||
        request.contentLength > 1024) {
      throw const FormatException();
    }
    final bytes = <int>[];
    await for (final chunk in request.timeout(const Duration(seconds: 4))) {
      bytes.addAll(chunk);
      if (bytes.length > 1024) throw const FormatException();
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic>) throw const FormatException();
    return value;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('Content-Security-Policy',
          "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
    _httpRequests++;
    try {
      final peer = request.connectionInfo?.remoteAddress;
      if (!active) {
        _reply(response, HttpStatus.gone);
      } else if (peer == null ||
          !_localAddress(peer) ||
          request.headers.value(HttpHeaders.hostHeader) !=
              Uri.parse(address).authority) {
        _reply(response, HttpStatus.forbidden);
      } else if (_httpRequests > 16) {
        _reply(response, HttpStatus.tooManyRequests);
      } else if (request.method == 'GET') {
        final content = sharedMusicQueueAssets[request.uri.path];
        if (content == null) {
          _reply(response, HttpStatus.notFound);
        } else {
          response.headers.contentType = ContentType.parse(content.mimeType);
          response.write(content.body);
        }
      } else if (request.method != 'POST') {
        _reply(response, HttpStatus.methodNotAllowed);
      } else if (request.headers.value('origin') != address) {
        _reply(response, HttpStatus.forbidden);
      } else {
        await _post(request);
      }
    } on FormatException {
      _reply(response, HttpStatus.badRequest);
    } on TimeoutException {
      _reply(response, HttpStatus.requestTimeout);
    } on Object {
      _reply(response, HttpStatus.serviceUnavailable);
    } finally {
      _httpRequests--;
      try {
        await response.close();
      } on IOException {
        // A guest may lose the connection before receiving the result.
      }
    }
  }

  void _reply(HttpResponse response, int status,
      [Map<String, Object> data = const {}]) {
    response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(data));
  }

  Future<void> _post(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    if (path == '/join') {
      final now = _clock.elapsed;
      _joinAttempts
          .removeWhere((time) => now - time >= const Duration(minutes: 1));
      if (_joinAttempts.length >= 24 || guests.length >= _maxGuests) {
        _reply(response, HttpStatus.tooManyRequests);
        return;
      }
      _joinAttempts.add(now);
      final body = await _readBody(request);
      if (!active || invitationExpired) {
        _reply(response, HttpStatus.gone);
      } else if (body['code'] != code && body['code'] != _invitation) {
        _reply(response, HttpStatus.forbidden);
      } else if (guests.length >= _maxGuests) {
        _reply(response, HttpStatus.tooManyRequests);
      } else {
        final key = _secret();
        _guests[key] = SharedQueueGuest<T>._(++_guestNumber);
        _changes.add(null);
        _reply(response, HttpStatus.ok, {'key': key});
      }
      return;
    }
    final key = request.headers.value('x-queue-guest');
    final guest = _guests[key];
    if (guest == null) {
      _reply(response, HttpStatus.unauthorized);
      return;
    }
    bool current() => active && identical(_guests[key], guest);
    final body = await _readBody(request);
    if (!current()) {
      _reply(response, HttpStatus.unauthorized);
      return;
    }
    if (path == '/search') {
      await _searchForGuest(response, guest, body['query'], current);
    } else if (path == '/add') {
      await _addForGuest(
          response, guest, body['requestId'], body['candidate'], current);
    } else {
      _reply(response, HttpStatus.notFound);
    }
  }

  Future<void> _searchForGuest(HttpResponse response, SharedQueueGuest<T> guest,
      Object? input, bool Function() current) async {
    final query = input is String ? input.trim() : '';
    if (query.length < 2 || query.length > 100) {
      _reply(response, HttpStatus.badRequest);
      return;
    }
    final now = _clock.elapsed;
    if (_searching ||
        _pendingAdds > 0 ||
        now - (guest._lastSearch ?? const Duration(seconds: -4)) <
            const Duration(seconds: 4)) {
      _reply(response, HttpStatus.tooManyRequests);
      return;
    }
    guest._lastSearch = now;
    _searching = true;
    try {
      final songs = await _search(query, current);
      if (!current()) {
        _reply(response, HttpStatus.unauthorized);
        return;
      }
      final results = <Map<String, String>>[];
      final seen = <String>{};
      for (final song in songs) {
        if (!seen.add(song.id)) continue;
        final token = _secret();
        guest._candidates[token] = song.item;
        results.add({
          'candidate': token,
          'title': song.title,
          'artist': song.artist,
        });
        if (results.length == 12) break;
      }
      while (guest._candidates.length > 36) {
        guest._candidates.remove(guest._candidates.keys.first);
      }
      _reply(response, HttpStatus.ok, {'results': results});
    } finally {
      _searching = false;
    }
  }

  Future<void> _addForGuest(HttpResponse response, SharedQueueGuest<T> guest,
      Object? id, Object? token, bool Function() current) async {
    if (id is! String || _requestId.stringMatch(id) != id || token is! String) {
      _reply(response, HttpStatus.badRequest);
      return;
    }
    final previous = guest._requests[id];
    if (previous != null) {
      _reply(
          response,
          previous.candidate == token
              ? await previous.result
              : HttpStatus.conflict);
      return;
    }
    final song = guest._candidates[token];
    if (song == null) {
      _reply(response, HttpStatus.notFound);
      return;
    }
    if (_pendingAdds >= 4 || guest._requests.length >= _maxRequestsPerGuest) {
      _reply(response, HttpStatus.tooManyRequests);
      return;
    }
    _pendingAdds++;
    final result = _addTail.then((_) async {
      try {
        if (!current()) return HttpStatus.unauthorized;
        final resolved = await _resolve(song, current);
        if (!current()) return HttpStatus.unauthorized;
        return resolved != null && await _append(resolved)
            ? HttpStatus.ok
            : HttpStatus.unprocessableEntity;
      } on Object {
        return HttpStatus.serviceUnavailable;
      } finally {
        _pendingAdds--;
      }
    });
    _addTail = result.then<void>((_) {});
    guest._requests[id] = (candidate: token, result: result);
    final status = await result;
    if (status == HttpStatus.serviceUnavailable) guest._requests.remove(id);
    _reply(response, status);
  }
}
