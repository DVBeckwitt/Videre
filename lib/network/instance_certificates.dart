import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;
import 'package:uuid/uuid.dart';

import '../utils/app_storage.dart';
import 'nerdvpn_origin.dart';
import 'network_proxy.dart';
import 'reloadable_http_client.dart';
import 'youtube_privacy.dart';

class InstanceCertificates extends ChangeNotifier {
  InstanceCertificates._();

  static final instance = InstanceCertificates._();
  static const _channel = MethodChannel('videre/proxy');
  static const _files = MethodChannel('videre/files');
  static const _linux = MethodChannel('videre/instance_certificate');
  static const _maxBytes = 64 * 1024;
  static const _begin = '-----BEGIN CERTIFICATE-----';
  static const _end = '-----END CERTIFICATE-----';
  final _trusted = <String, ({SecurityContext context, String fingerprint})>{};
  bool _validating = false;

  static String? originFor(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.host.contains('%') ||
        uri.host.endsWith('.') ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        isOfficialYoutubeUrl(uri) ||
        isNerdVpnUrl(uri.origin)) {
      return null;
    }
    return uri.origin;
  }

  Iterable<String> get origins => _trusted.keys;
  String? fingerprintFor(String origin) => _trusted[origin]?.fingerprint;

  SecurityContext? contextFor(Uri uri) => _trusted.isEmpty ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty
      ? null
      : _trusted[uri.origin]?.context;

  static String _pem(List<int> der) {
    final encoded = base64Encode(der);
    final lines = RegExp('.{1,64}').allMatches(encoded).map((m) => m[0]);
    return "$_begin\n${lines.join('\n')}\n$_end\n";
  }

  static Uint8List _decode(String pem) {
    if (pem.length > _maxBytes) throw const FormatException();
    final text = pem.trim();
    if (!text.startsWith(_begin) || !text.endsWith(_end)) {
      throw const FormatException();
    }
    final body = text
        .substring(_begin.length, text.length - _end.length)
        .replaceAll(RegExp(r'\s'), '');
    final der = base64Decode(body);
    if (der.isEmpty || der.first != 0x30 || base64Encode(der) != body) {
      throw const FormatException();
    }
    return der;
  }

  static SecurityContext _context(String pem) {
    try {
      return SecurityContext(withTrustedRoots: true)
        ..setTrustedCertificatesBytes(ascii.encode(pem));
    } on TlsException {
      throw const FormatException('Invalid X.509 certificate');
    }
  }

  static String _digest(List<int> der) => sha256
      .convert(der)
      .bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join(':')
      .toUpperCase();

  static String fingerprint(String pem) {
    final der = _decode(pem);
    _context(_pem(der));
    return _digest(der);
  }

  Future<String?> pickCertificate() async {
    final Uint8List? bytes;
    if (usesLinuxStorage) {
      final file = await openFile(acceptedTypeGroups: [
        const XTypeGroup(
            label: 'X.509', extensions: ['pem', 'cer', 'crt', 'der'])
      ]);
      if (file == null) return null;
      if (await file.length() > _maxBytes) throw const FormatException();
      final data = BytesBuilder(copy: false);
      await for (final chunk in file.openRead()) {
        if (data.length + chunk.length > _maxBytes) {
          throw const FormatException();
        }
        data.add(chunk);
      }
      bytes = data.takeBytes();
    } else {
      bytes = await _files.invokeMethod<Uint8List>('openCertificate');
    }
    if (bytes == null) return null;
    if (bytes.isEmpty || bytes.length > _maxBytes) {
      throw const FormatException();
    }
    return bytes.first == 0x30 ? _pem(bytes) : ascii.decode(bytes);
  }

  Future<void> initialize() async {
    try {
      final saved = usesLinuxStorage
          ? await _linuxCertificates()
          : await _channel
              .invokeMapMethod<String, String>('getInstanceCertificates');
      _load(saved ?? {});
    } on Exception catch (error) {
      if (!usesLinuxStorage && error is! PlatformException) rethrow;
      _load({});
      Logger('InstanceCertificates')
          .warning('Cannot load certificates (${error.runtimeType}).');
    }
  }

  Future<void> _validateLinux(Uint8List der) async {
    if (await _linux.invokeMethod<bool>('validate', der) != true) {
      throw const FormatException('Invalid X.509 certificate');
    }
  }

  Future<Map<String, String>> _linuxCertificates(
      {String? origin, String? certificate}) async {
    final folder = await appStorageDirectory();
    final file = File(path.join(folder.path, 'instance-certificates.json'));
    final saved = <String, String>{};
    if (await file.exists()) {
      final stored = jsonDecode(await file.readAsString());
      if (stored is! Map<String, dynamic>) throw const FormatException();
      for (final entry in stored.entries) {
        if (originFor(entry.key) != entry.key || entry.value is! String) {
          continue;
        }
        try {
          final der = _decode(entry.value as String);
          await _validateLinux(der);
          saved[entry.key] = _pem(der);
        } on FormatException {
          Logger('InstanceCertificates')
              .warning('Ignoring an invalid saved certificate.');
        }
      }
    }
    if (origin == null) return saved;
    if (certificate == null) {
      saved.remove(origin);
    } else {
      saved[origin] = certificate;
    }
    final contents = jsonEncode(saved);
    final temporary = File('${file.path}.${const Uuid().v4()}.tmp');
    try {
      await temporary.writeAsString(contents, flush: true);
      await temporary.rename(file.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    if (await file.readAsString() != contents) {
      throw const FileSystemException(
          'Could not verify instance certificates.');
    }
    return saved;
  }

  void _load(Map<String, String> saved) {
    _trusted.clear();
    for (final entry in saved.entries) {
      if (originFor(entry.key) != entry.key) continue;
      try {
        final der = _decode(entry.value);
        _trusted[entry.key] =
            (context: _context(_pem(der)), fingerprint: _digest(der));
      } on FormatException {
        Logger('InstanceCertificates')
            .warning('Ignoring an invalid saved certificate.');
      }
    }
    ReloadableHttpClient.resetAll();
    notifyListeners();
  }

  Future<void> setCertificate(String origin, String? pem) async {
    if (originFor(origin) != origin) {
      throw const FormatException('Invalid HTTPS origin');
    }
    final proxy = NetworkProxy.instance;
    if (_validating || proxy.isChanging) {
      throw StateError('A network change is already in progress.');
    }
    final certificate = pem == null ? null : _pem(_decode(pem));
    final arguments = {'origin': origin, 'certificate': certificate};
    if (certificate != null) {
      _context(certificate);
      final revision = proxy.revision;
      final previous = fingerprintFor(origin);
      _validating = true;
      try {
        if (usesLinuxStorage) {
          await _validateLinux(_decode(certificate));
        } else {
          await _channel.invokeMethod<void>(
              'validateInstanceCertificate', arguments);
        }
      } finally {
        _validating = false;
      }
      if (revision != proxy.revision || previous != fingerprintFor(origin)) {
        throw StateError('Network settings changed during validation.');
      }
    }
    await proxy.changeCertificates(() async {
      final Map<String, String>? saved;
      try {
        saved = usesLinuxStorage
            ? await _linuxCertificates(origin: origin, certificate: certificate)
            : await _channel.invokeMapMethod<String, String>(
                'setInstanceCertificate', arguments);
      } on Exception catch (error) {
        if (!usesLinuxStorage && error is! PlatformException) rethrow;
        await initialize();
        rethrow;
      }
      _load(saved ?? {});
      if (saved == null ||
          saved[origin] != certificate ||
          (certificate != null && !_trusted.containsKey(origin))) {
        throw StateError('Could not verify the saved certificate.');
      }
    });
  }
}
