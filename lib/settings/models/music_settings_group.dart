import '../../l10n/generated/app_localizations.dart';

enum MusicSettingsGroup {
  playbackAndSound,
  queueAndControls,
  playerAppearance,
  libraryAndPrivacy,
  downloadsAndStorage;

  String title(AppLocalizations locals) => switch (this) {
        playbackAndSound => locals.musicSettingsPlaybackAndSound,
        queueAndControls => locals.musicSettingsQueueAndControls,
        playerAppearance => locals.musicSettingsPlayerAppearance,
        libraryAndPrivacy => locals.musicSettingsLibraryAndPrivacy,
        downloadsAndStorage => locals.musicSettingsDownloadsAndStorage,
      };
}
