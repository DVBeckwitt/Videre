import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:pub_semver/pub_semver.dart';

import '../../network/direct_http_client.dart';
import '../../network/network_proxy.dart';
import '../../network/reloadable_http_client.dart';

const _releases = '/repos/DVBeckwitt/Videre/releases';
final _official = RegExp(r'^\d+\.\d+\.\d+(?:-beta\.\d+)?$');

Version? _version(String value) {
  if (value.length > 64 || !_official.hasMatch(value)) return null;
  try {
    return Version.parse(value);
  } on FormatException {
    return null;
  }
}

/// Results belong to one installed version. Construct the link locally rather
/// than trusting a release description, asset URL or cached external address.
class AppUpdateStatus {
  final String installed;
  final DateTime checkedAt;
  final String? available;
  final bool failed;

  const AppUpdateStatus(this.installed, this.checkedAt,
      {this.available, this.failed = false});

  static AppUpdateStatus? read(String? value, String installed) {
    if (value == null) return null;
    try {
      final data = jsonDecode(value);
      if (data is! Map || data['installed'] != installed) return null;
      final current = _version(installed.split('+').first);
      final date = DateTime.tryParse(data['checkedAt'] as String);
      if (current == null || date == null) return null;
      final next = data['available'] as String?;
      if (next != null) {
        final candidate = _version(next);
        if (candidate == null ||
            candidate <= current ||
            (!current.isPreRelease && candidate.isPreRelease)) {
          return null;
        }
      }
      return AppUpdateStatus(installed, date,
          available: next, failed: data['failed'] == true);
    } on Object {
      return null;
    }
  }

  String encode() => jsonEncode({
        'installed': installed,
        'checkedAt': checkedAt.toUtc().toIso8601String(),
        'available': available,
        'failed': failed,
      });

  Uri? get release => available == null
      ? null
      : Uri.https('github.com', '/DVBeckwitt/Videre/releases/tag/v$available');

  bool due(DateTime now) =>
      now.isBefore(checkedAt) ||
      now.difference(checkedAt) >= const Duration(days: 1);
}

http.Client _client() => IOClient(ReloadableHttpClient(() {
      final client = createDirectHttpClient();
      NetworkProxy.instance.configureClient(client,
          requireValidCertificate: true, validateDestination: (uri) {
        if (uri.scheme != 'https' ||
            uri.host != 'api.github.com' ||
            uri.port != 443 ||
            uri.userInfo.isNotEmpty ||
            !{_releases, '$_releases/latest'}.contains(uri.path)) {
          throw const FormatException();
        }
      });
      return client;
    }));

/// Only published releases with an uploaded Android package can be offered.
/// Stable builds use the stable endpoint even during a run of beta releases.
Future<String?> latestAppUpdate(String installed,
    {http.Client Function() createClient = _client}) async {
  final current = _version(installed.split('+').first);
  if (current == null) throw const FormatException();
  final uri = current.isPreRelease
      ? Uri.https('api.github.com', _releases, {'per_page': '10'})
      : Uri.https('api.github.com', '$_releases/latest');
  final request = http.Request('GET', uri)
    ..followRedirects = false
    ..headers.addAll({
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'Videre',
    });
  final client = createClient();
  Future<List<int>> read() async {
    final response = await client.send(request);
    if (response.statusCode != 200) throw const FormatException();
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 512 * 1024) {
        throw const FormatException();
      }
      bytes.addAll(chunk);
    }
    return bytes;
  }

  try {
    final bytes = await read().timeout(const Duration(seconds: 10));
    final data = jsonDecode(utf8.decode(bytes));
    final releases = current.isPreRelease ? data : [data];
    if (releases is! List) throw const FormatException();
    Version? latest;
    for (final release in releases.whereType<Map>()) {
      final tag = release['tag_name'];
      if (tag is! String || !tag.startsWith('v') || release['draft'] != false) {
        continue;
      }
      final version = _version(tag.substring(1));
      if (version == null ||
          release['prerelease'] != version.isPreRelease ||
          (!current.isPreRelease && version.isPreRelease)) {
        continue;
      }
      final assets = release['assets'];
      if (assets is! List ||
          !assets.whereType<Map>().any((asset) =>
              asset['name'] == 'app-release.apk' &&
              asset['state'] == 'uploaded')) {
        continue;
      }
      if (latest == null || version > latest) latest = version;
    }
    if (latest == null) throw const FormatException();
    return latest > current ? latest.toString() : null;
  } finally {
    client.close();
  }
}
