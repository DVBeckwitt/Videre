import 'package:flutter/foundation.dart';

import '../../network/connectivity.dart';

enum MusicPrefetchAdmission { allowed, waitingForWifi, unavailable }

/// Admission for speculative network reads. A local source and a foreground
/// play request never need this permission.
class MusicPrefetchNetworkPolicy extends ValueNotifier<MusicPrefetchAdmission> {
  static final instance = MusicPrefetchNetworkPolicy();

  MusicPrefetchNetworkPolicy() : super(MusicPrefetchAdmission.unavailable);

  final _wifiAvailable = ValueNotifier(false);

  /// Audio preloading needs Wi-Fi independently of the download policy.
  /// The native reader also requires an unmetered connection.
  ValueListenable<bool> get wifiAvailable => _wifiAvailable;

  void update(DownloadConnectivity network, {required bool wifiOnly}) {
    _wifiAvailable.value = network.online && network.wifi;
    if (wifiOnly && !network.wifi) {
      value = MusicPrefetchAdmission.waitingForWifi;
    } else {
      value = network.online
          ? MusicPrefetchAdmission.allowed
          : MusicPrefetchAdmission.unavailable;
    }
  }

  void suspend() {
    _wifiAvailable.value = false;
    value = MusicPrefetchAdmission.unavailable;
  }

  @override
  void dispose() {
    _wifiAvailable.dispose();
    super.dispose();
  }
}

extension MusicPrefetchWifiAvailability
    on ValueListenable<MusicPrefetchAdmission> {
  static final _unknownWifi = ValueNotifier(false);

  ValueListenable<bool> get wifiAvailable => switch (this) {
        MusicPrefetchNetworkPolicy(:final wifiAvailable) => wifiAvailable,
        _ => _unknownWifi,
      };
}
