import 'package:flutter/foundation.dart';

import '../../network/connectivity.dart';

enum MusicPrefetchAdmission { allowed, waitingForWifi, unavailable }

/// Admission for speculative network reads. A local source and a foreground
/// play request never need this permission.
class MusicPrefetchNetworkPolicy extends ValueNotifier<MusicPrefetchAdmission> {
  static final instance = MusicPrefetchNetworkPolicy();

  MusicPrefetchNetworkPolicy() : super(MusicPrefetchAdmission.unavailable);

  void update(DownloadConnectivity network, {required bool wifiOnly}) {
    if (wifiOnly && !network.wifi) {
      value = MusicPrefetchAdmission.waitingForWifi;
    } else {
      value = network.online
          ? MusicPrefetchAdmission.allowed
          : MusicPrefetchAdmission.unavailable;
    }
  }

  void suspend() => value = MusicPrefetchAdmission.unavailable;
}
