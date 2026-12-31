import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'linux_wifi.dart';

typedef DownloadConnectivity = ({bool wifi, bool online});

final _linuxWifi = LinuxWifi();
@visibleForTesting
LinuxWifi? debugLinuxWifi;

bool get _linux => !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

const _network = MethodChannel('videre/network');
bool get _hasNetworkPlugin =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

// Video Home and both download consumers share Android's single event sink.
final _networkChanges = _hasNetworkPlugin
    ? const EventChannel('videre/network_changes').receiveBroadcastStream()
    : const Stream<Object?>.empty();

/// Keep repeated events because a method read can see an intervening outage.
Stream<DownloadConnectivity> get downloadConnectivityChanges => _linux
    ? (debugLinuxWifi ?? _linuxWifi).changes.map(_decodeConnectivity)
    : _networkChanges.map(_decodeConnectivity);

Stream<bool> get wifiConnectivityChanges =>
    downloadConnectivityChanges.map((state) => state.wifi).distinct();

/// Reports whether the app has a default network, including local and VPN routes.
final Stream<bool> networkConnectivityChanges = _networkChanges
    .map((value) => value is Map ? value['connected'] : null)
    .where((value) => value is bool)
    .cast<bool>()
    .distinct();

DownloadConnectivity _decodeConnectivity(Object? value) => switch (value) {
      Map<Object?, Object?> state => (
          wifi: state['wifi'] == true,
          online: state['connected'] != false
        ),
      bool wifi => (wifi: wifi, online: true),
      _ => (wifi: false, online: true),
    };

Future<DownloadConnectivity> readDownloadConnectivity() async {
  if (_linux) return (wifi: await isWifiConnected(), online: true);
  if (!_hasNetworkPlugin) return (wifi: false, online: true);
  try {
    final value = await _network.invokeMethod<Object?>('readConnectivity');
    if (value != null) return _decodeConnectivity(value);
  } on PlatformException {
    // If monitoring is unavailable, let transport errors handle reachability.
  } on MissingPluginException {
    // An older native implementation may still report Wi-Fi separately.
  }
  return (wifi: await isWifiConnected(), online: true);
}

Future<bool> isWifiConnected() async {
  if (_linux) return (debugLinuxWifi ?? _linuxWifi).read();
  if (!_hasNetworkPlugin) return false;
  try {
    return await _network.invokeMethod<bool>('isWifiConnected') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// Reads the current default network independently of the shared event stream.
/// Null indicates that the platform could not report connectivity.
/// [requirePlugin] distinguishes an unsupported platform from an unknown state.
Future<bool?> isNetworkConnected({bool requirePlugin = false}) async {
  if (!_hasNetworkPlugin) {
    if (requirePlugin) throw MissingPluginException();
    return null;
  }
  try {
    return await _network.invokeMethod<bool>('isNetworkConnected');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    if (requirePlugin) rethrow;
    return null;
  }
}

/// The app's default route, identified by an ephemeral native token. Online
/// describes a usable default network, independently of its Internet capability
/// or Wi-Fi transport. Readiness also requires available, unsuspended capabilities.
class NetworkRouteSnapshot {
  final String? routeId;
  final bool online;
  final bool ready;
  final bool blocked;
  final Set<String> transports;
  final int revision;

  const NetworkRouteSnapshot({
    required this.routeId,
    required this.online,
    required this.ready,
    required this.blocked,
    required this.transports,
    required this.revision,
  });

  static NetworkRouteSnapshot? decode(Object? value) {
    if (value is! Map ||
        value['revision'] is! int ||
        value['connected'] is! bool ||
        value['ready'] is! bool ||
        value['blocked'] is! bool ||
        value['transports'] is! List) {
      return null;
    }
    final routeId = value['routeId'];
    if (routeId != null && routeId is! String) return null;
    return NetworkRouteSnapshot(
      routeId: routeId as String?,
      online: value['connected'] as bool,
      ready: value['ready'] as bool,
      blocked: value['blocked'] as bool,
      transports:
          Set.unmodifiable((value['transports'] as List).whereType<String>()),
      revision: value['revision'] as int,
    );
  }

  bool differsFrom(NetworkRouteSnapshot other) =>
      routeId != other.routeId ||
      online != other.online ||
      ready != other.ready ||
      blocked != other.blocked ||
      transports.length != other.transports.length ||
      !transports.containsAll(other.transports);
}

/// Shares the existing engine event channel. Legacy platforms may still
/// supply Wi-Fi or connectivity booleans without route identity and readiness.
final Stream<NetworkRouteSnapshot> networkRouteChanges = _networkChanges
    .map(NetworkRouteSnapshot.decode)
    .where((snapshot) => snapshot != null)
    .cast<NetworkRouteSnapshot>();

Future<NetworkRouteSnapshot?> readNetworkRoute() async {
  if (!_hasNetworkPlugin) return null;
  try {
    return NetworkRouteSnapshot.decode(
        await _network.invokeMethod<Object?>('readConnectivity'));
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}
