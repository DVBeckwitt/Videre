import 'package:flutter/foundation.dart';

import '../../globals.dart';
import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../services/music_provider_consent.dart';

abstract final class MusicSimilarRadioPreferences {
  static final _consent = MusicProviderConsent(musicSimilarRadioSettingName);

  static ValueListenable<int> get revision => _consent.revision;

  static bool enabled(IDbClient database) =>
      database.profileId == db.profileId && _consent.enabled;

  static Future<void> setEnabled(IDbClient database, bool enabled,
          {String? expectedProfileId}) =>
      _consent.setEnabled(enabled,
          expectedProfileId: expectedProfileId ?? database.profileId);
}
