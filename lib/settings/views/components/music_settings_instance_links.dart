import 'package:flutter/widgets.dart';

typedef OpenInstancePreference = void Function(
  BuildContext context, {
  required bool television,
});

/// The Instances feature can expose its canonical activity editors here as
/// each activity gains routing support. Place it above the settings navigator
/// so both the regular Music page and Settings Search resolve the same links.
class MusicSettingsInstanceLinks extends InheritedWidget {
  const MusicSettingsInstanceLinks({
    super.key,
    this.openMusic,
    this.openDownloads,
    required super.child,
  });

  final OpenInstancePreference? openMusic;
  final OpenInstancePreference? openDownloads;

  static MusicSettingsInstanceLinks? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MusicSettingsInstanceLinks>();

  @override
  bool updateShouldNotify(MusicSettingsInstanceLinks oldWidget) =>
      openMusic != oldWidget.openMusic ||
      openDownloads != oldWidget.openDownloads;
}
