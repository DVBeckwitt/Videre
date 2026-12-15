import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'watch_cast_source.dart';

enum WatchCastKind { fcast, chromecast }

class WatchCastReceiver {
  final WatchCastKind kind;
  final String id;
  final String name;
  final String? address;
  final int? port;
  final int version;

  const WatchCastReceiver(this.kind, this.id, this.name,
      {this.address, this.port, this.version = 0});

  factory WatchCastReceiver.fromMap(Map<Object?, Object?> value) =>
      WatchCastReceiver(
        WatchCastKind.values.byName(value['type']! as String),
        value['id']! as String,
        value['name']! as String,
        address: value['address'] as String?,
        port: value['port'] as int?,
        version: value['version'] as int? ?? 0,
      );
}

enum WatchCastPhase { waiting, playing, paused, ended, lost }

typedef WatchCastStatus = ({WatchCastPhase phase, Duration position});

abstract interface class WatchCastSender {
  InternetAddress get peerAddress;
  InternetAddress get localAddress;
  Future<void> load(Uri url, String mime, String title, Duration position);
  Future<WatchCastStatus> status();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> close();
}

const _channel = MethodChannel('videre/watch_cast');

Future<void> startWatchCastDiscovery() =>
    _channel.invokeMethod('startDiscovery');

Future<void> stopWatchCastDiscovery() => _channel.invokeMethod('stopDiscovery');

Future<List<WatchCastReceiver>> discoverWatchCastReceivers() async {
  final response = await _channel.invokeListMethod<Object?>('receivers');
  return (response ?? [])
      .cast<Map<Object?, Object?>>()
      .map(WatchCastReceiver.fromMap)
      .toList();
}

class ChromeWatchCastSender implements WatchCastSender {
  @override
  final InternetAddress localAddress;
  @override
  final InternetAddress peerAddress;

  ChromeWatchCastSender._(this.localAddress, this.peerAddress);

  static Future<ChromeWatchCastSender> connect(
      WatchCastReceiver receiver) async {
    await _channel.invokeMethod<void>('select', {'id': receiver.id});
    try {
      final deadline = Stopwatch()..start();
      while (deadline.elapsed < const Duration(seconds: 12)) {
        final result =
            await _channel.invokeMapMethod<String, String>('connection');
        if (result != null) {
          return ChromeWatchCastSender._(InternetAddress(result['local']!),
              InternetAddress(result['remote']!));
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      throw WatchCastFailure.unavailable;
    } catch (_) {
      await _channel.invokeMethod<void>('stop');
      rethrow;
    }
  }

  @override
  Future<void> load(Uri url, String mime, String title, Duration position) =>
      _channel.invokeMethod<void>('load', {
        'url': url.toString(),
        'mime': mime,
        'title': title,
        'time': position.inMilliseconds,
      }).timeout(const Duration(seconds: 15));

  @override
  Future<WatchCastStatus> status() async {
    final result = await _channel.invokeMapMethod<String, Object?>('status');
    return (
      phase: WatchCastPhase.values.byName(result!['phase']! as String),
      position: Duration(milliseconds: result['time']! as int),
    );
  }

  @override
  Future<void> play() => _channel.invokeMethod<void>('play');

  @override
  Future<void> pause() => _channel.invokeMethod<void>('pause');

  @override
  Future<void> seek(Duration position) =>
      _channel.invokeMethod<void>('seek', {'time': position.inMilliseconds});

  @override
  Future<void> close() => _channel.invokeMethod<void>('stop');
}

class FWatchCastSender implements WatchCastSender {
  static const _maxPacket = 32000;
  final Socket _socket;
  final _packet = Uint8List(_maxPacket + 4);
  int _received = 0;
  int _packetLength = 4;
  final _handshake = Completer<void>();
  late final Timer _heartbeat;
  DateTime _lastReceived = DateTime.now();
  WatchCastStatus _status = (
    phase: WatchCastPhase.waiting,
    position: Duration.zero,
  );
  String? _content;
  Duration? _startPosition;
  bool _verifiedContent = false;
  bool _closed = false;

  FWatchCastSender._(this._socket) {
    _socket.listen(_read, onDone: _lose, onError: (_) => _lose());
    _send(11, {'version': 3});
    _send(12);
    _heartbeat = Timer.periodic(const Duration(seconds: 3), (_) {
      if (DateTime.now().difference(_lastReceived) >
          const Duration(seconds: 9)) {
        _lose();
      } else {
        _send(12);
      }
    });
  }

  static Future<FWatchCastSender> connect(WatchCastReceiver receiver) async {
    final peer = InternetAddress.tryParse(receiver.address ?? '');
    if (peer == null || receiver.port == null) {
      throw WatchCastFailure.unsupportedReceiver;
    }
    final socket = await Socket.connect(peer, receiver.port!,
        timeout: const Duration(seconds: 4));
    final result = FWatchCastSender._(socket);
    try {
      await result._handshake.future.timeout(const Duration(seconds: 4));
      return result;
    } catch (_) {
      await result.close();
      rethrow;
    }
  }

  @override
  InternetAddress get localAddress => _socket.address;

  @override
  InternetAddress get peerAddress => _socket.remoteAddress;

  void _send(int opcode, [Map<String, Object?>? body]) {
    if (_closed) return;
    final payload =
        body == null ? const <int>[] : utf8.encode(jsonEncode(body));
    final length = payload.length + 1;
    if (length > _maxPacket) throw WatchCastFailure.unsupportedVideo;
    final packet = Uint8List(length + 4);
    ByteData.sublistView(packet).setUint32(0, length, Endian.little);
    packet[4] = opcode;
    packet.setRange(5, packet.length, payload);
    _socket.add(packet);
  }

  void _read(Uint8List data) {
    try {
      var offset = 0;
      while (offset < data.length) {
        final count =
            (_packetLength - _received).clamp(0, data.length - offset);
        _packet.setRange(_received, _received + count, data, offset);
        _received += count;
        offset += count;
        if (_received != _packetLength) continue;
        if (_packetLength == 4) {
          final size =
              ByteData.sublistView(_packet).getUint32(0, Endian.little);
          if (size < 1 || size > _maxPacket) throw const FormatException();
          _packetLength = size + 4;
        } else {
          _lastReceived = DateTime.now();
          _handle(_packet[4], Uint8List.sublistView(_packet, 5, _packetLength));
          if (_closed) return;
          _packetLength = 4;
          _received = 0;
        }
      }
    } catch (_) {
      _lose();
    }
  }

  void _handle(int opcode, Uint8List payload) {
    if (opcode == 12) {
      _send(13);
      return;
    }
    if (opcode == 13 && !_handshake.isCompleted) {
      _handshake.complete();
      return;
    }
    if (opcode == 9 && _content != null) {
      _lose();
      return;
    }
    if (!const {6, 11, 15}.contains(opcode)) return;
    final body = jsonDecode(utf8.decode(payload));
    if (body is! Map<String, dynamic>) throw const FormatException();
    if (opcode == 11) {
      // Receivers advertising a newer version can negotiate the v3 subset.
      // Only the short-lived relay URL travels on this legacy connection.
      final version = body['version'];
      if (version is int && version >= 3) {
        _send(14, {'appName': 'Videre'});
      }
      return;
    }
    if (_content == null) return;
    if (opcode == 15) {
      final url = (body['playData'] as Map?)?['url'] ?? body['url'];
      if (url is String) {
        if (url != _content) {
          // Another sender owns the receiver now.
          _content = null;
          _lose();
        } else {
          _verifiedContent = true;
        }
      }
      return;
    }
    final position = body['time'];
    if (position is! num ||
        !position.isFinite ||
        position < 0 ||
        position > Duration.secondsPerDay * 365) {
      if (body['state'] == 0 && _startPosition == null) {
        _status = (phase: WatchCastPhase.ended, position: _status.position);
      }
      return;
    }
    final elapsed = Duration(milliseconds: (position * 1000).round());
    final phase = switch (body['state']) {
      1 => WatchCastPhase.playing,
      2 => WatchCastPhase.paused,
      0 => WatchCastPhase.ended,
      _ => WatchCastPhase.waiting,
    };
    if (_startPosition != null) {
      if (phase != WatchCastPhase.playing ||
          elapsed < _startPosition! ||
          elapsed - _startPosition! > const Duration(seconds: 20)) {
        return;
      }
      _startPosition = null;
    }
    _status = (
      phase: phase,
      position: elapsed,
    );
  }

  void _lose() {
    if (_closed) return;
    _closed = true;
    _heartbeat.cancel();
    if (!_handshake.isCompleted) {
      _handshake.completeError(WatchCastFailure.connectionLost);
    }
    _status = (phase: WatchCastPhase.lost, position: _status.position);
    _socket.destroy();
  }

  @override
  Future<void> load(
      Uri url, String mime, String title, Duration position) async {
    _content = url.toString();
    _startPosition = position;
    _send(1, {
      'url': _content,
      'container': mime,
      'time': position.inMilliseconds / 1000,
      'metadata': {'type': 0, 'title': title},
    });
  }

  @override
  Future<WatchCastStatus> status() async => _status;

  @override
  Future<void> play() async => _send(3);

  @override
  Future<void> pause() async => _send(2);

  @override
  Future<void> seek(Duration position) async =>
      _send(5, {'time': position.inMilliseconds / 1000});

  @override
  Future<void> close() async {
    if (_closed) return;
    try {
      if (_content != null && (_verifiedContent || _startPosition == null)) {
        _send(4);
        await _socket.flush().timeout(const Duration(seconds: 1));
      }
    } finally {
      _lose();
    }
  }
}
