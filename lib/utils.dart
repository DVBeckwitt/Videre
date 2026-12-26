import 'package:clipious/utils/motion.dart';
import 'dart:math';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:intl/intl.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/sharelink.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:logging/logging.dart';
import 'package:share_plus/share_plus.dart';

import 'utils/models/country.dart';
import 'videos/models/video.dart';

const phoneMax = 600;

var log = Logger('Utils');

enum DeviceType { phone, tablet, tv }

double tabletMaxVideoWidth =
    getDeviceType() == DeviceType.phone ? double.infinity : 500;

bool isPhoneLandscape(BuildContext context) {
  var size = MediaQuery.sizeOf(context);
  return getDeviceType() == DeviceType.phone && size.height < size.width;
}

const List<LogicalKeyboardKey> selectKeys = [
  LogicalKeyboardKey.accept,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.open
];
const List<int> selectPhysicalKeys = [];

final selectKeyShortcuts = Map<ShortcutActivator, Intent>.unmodifiable({
  for (final key in selectKeys) SingleActivator(key): const ActivateIntent(),
});

bool isOk(LogicalKeyboardKey key, {PhysicalKeyboardKey? physicalKeyboardKey}) {
  log.fine(
      'Received key event, Logical: ${key.debugName}, Physical ${physicalKeyboardKey?.debugName}');
  return selectKeys.any((element) => element == key) ||
      selectPhysicalKeys
          .any((element) => element == physicalKeyboardKey?.usbHidUsage);
}

String prettyDurationCustom(Duration duration) {
  var components = <String>[];

  var hours = duration.inHours % 24;
  if (hours != 0) {
    components.add('$hours:');
  }
  var minutes = duration.inMinutes % 60;
  components.add('${minutes.toString().padLeft(2, '0')}:');

  var seconds = duration.inSeconds % 60;
  components.add(seconds.toString().padLeft(2, '0'));
  return components.join();
}

NumberFormat compactCurrency = NumberFormat.compactCurrency(
  decimalDigits: 2,
  symbol:
      '', // if you want to add currency symbol then pass that in this else leave it empty.
);

Future<void> showAlertDialog(
    BuildContext context, String title, List<Widget> body,
    {List<Widget>? actions}) async {
  var locals = AppLocalizations.of(context)!;
  return showDialog<void>(
    animationStyle: AppMotion.dialogStyle(context),
    context: context,
    barrierDismissible: false, // user must tap button!
    builder: (BuildContext context) {
      return AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: ListBody(
            children: body,
          ),
        ),
        actions: actions ??
            <Widget>[
              TextButton(
                child: Text(locals.ok),
                onPressed: () {
                  Navigator.of(context).pop();
                },
              ),
            ],
      );
    },
  );
}

void showSharingSheet(BuildContext context, ShareLinks links,
    {bool showTimestampOption = false,
    bool inPlayer = false,
    bool Function()? isCurrent}) {
  if (isCurrent?.call() == false) return;
  var locals = AppLocalizations.of(context)!;
  final profileId = db.profileId;
  final owner = db.forProfile(profileId);
  final app = context.read<AppCubit?>();
  final revision = app?.state.sessionRevision;
  final selected = app?.state.server;
  // Capture this occurrence's position while it still uses the original
  // recording's timeline.
  final playback =
      showTimestampOption ? context.read<PlayerCubit>().state : null;
  final online = playback?.currentlyPlaying;
  final timelineId = online == null
      ? playback?.offlineCurrentlyPlaying?.videoId
      : musicTimelineId(online);
  final sharingPosition = playback != null &&
          links is Video &&
          links.videoId == timelineId &&
          !playback.hasEditedDownloadTimeline
      ? playback.position
      : null;
  bool shareWithTimestamp = false;
  bool sharing = false;
  bool failed = false;
  Duration? timestamp() => shareWithTimestamp ? sharingPosition : null;

  // A video menu can close while handing off to this sheet.
  bool currentSession(BuildContext sheetContext) =>
      sheetContext.mounted &&
      db.profileId == profileId &&
      isCurrent?.call() != false &&
      (app == null ||
          (!app.isClosed &&
              !app.state.globalLoading &&
              !app.state.sessionRecoveryRequired &&
              app.state.sessionRevision == revision &&
              app.state.server?.accountId == selected?.accountId &&
              app.state.server?.url == selected?.url));

  showSafeModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext context) {
      final sheet = StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          setShowTimeStamp(bool? value) {
            setState(() {
              shareWithTimestamp = value ?? false;
            });
          }

          Future<void> share({required bool youtube}) async {
            if (sharing || !currentSession(context)) return;
            final position = timestamp();
            setState(() {
              sharing = true;
              failed = false;
            });
            try {
              final server = await owner.getCurrentlySelectedServer();
              if (!currentSession(context) ||
                  ModalRoute.of(context)?.isCurrent != true) {
                return;
              }
              final saved = owner.getAccount(server.accountId);
              if (saved?.inUse != true ||
                  saved!.url != server.url ||
                  server.profileId != profileId ||
                  (selected != null &&
                      (server.accountId != selected.accountId ||
                          server.url != selected.url))) {
                return;
              }
              final link = youtube
                  ? links.getYoutubeLink(position?.inSeconds)
                  : links.getInvidiousLink(
                      Server(
                        url: owner
                                .getSettings(sharingInstanceUrlSettingName)
                                ?.value ??
                            server.url,
                      ),
                      position?.inSeconds);
              await SharePlus.instance
                  .share(ShareParams(text: link.toString()));
              if (currentSession(context) &&
                  ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            } catch (_) {
              if (currentSession(context)) {
                setState(() => failed = true);
              }
            } finally {
              if (context.mounted) {
                setState(() => sharing = false);
              }
            }
          }

          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FilledButton.tonal(
                  onPressed: sharing ? null : () => share(youtube: false),
                  child: Text(locals.shareInvidiousLink),
                ),
                FilledButton.tonal(
                  onPressed: sharing ? null : () => share(youtube: true),
                  child: Text(locals.shareYoutubeLink),
                ),
                if (failed) Text(locals.error),
                if (sharingPosition != null)
                  InkWell(
                    onTap: sharing
                        ? null
                        : () => setShowTimeStamp(!shareWithTimestamp),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Checkbox(
                          value: shareWithTimestamp,
                          onChanged: sharing ? null : setShowTimeStamp,
                        ),
                        Flexible(child: Text(locals.shareLinkWithTimestamp)),
                      ],
                    ),
                  )
              ],
            ),
          );
        },
      );
      final scrollable = SingleChildScrollView(child: sheet);
      return inPlayer ? PlayerModalBackHandler(child: scrollable) : scrollable;
    },
  );
}

DeviceType getDeviceType() {
  final data = MediaQueryData.fromView(
      WidgetsBinding.instance.platformDispatcher.implicitView!);
  return data.size.shortestSide < 600 ? DeviceType.phone : DeviceType.tablet;
}

Future<bool> isDeviceTv() async {
  if (db.getSettings(forceTvUiSettingName)?.value == 'true') return true;
  try {
    final androidInfo = await DeviceInfoPlugin().androidInfo;
    return androidInfo.systemFeatures.contains('android.software.leanback');
  } on MissingPluginException {
    // A headless engine cannot display the startup recovery screen.
    log.info('Device info unavailable. Using the default mobile layout.');
    return false;
  }
}

int getGridCount(BuildContext context) {
  double width = MediaQuery.of(context).size.width;
  if (width < phoneMax) {
    return 1;
  }

  return max(2, (width / 300).floor() - 1);
}

double getGridAspectRatio(BuildContext context) {
  final fontSize = Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14;
  final scale =
      max(1.0, MediaQuery.textScalerOf(context).scale(fontSize) / fontSize);
  // Preserve the 16:9 artwork while giving labels their scaled vertical space.
  final labelHeight = getGridCount(context) > 1 ? 6 : 4;
  return 16 / (9 + labelHeight * scale);
}

okCancelDialog(
    BuildContext context, String title, String message, Function() onOk) {
  var locals = AppLocalizations.of(context)!;
  showDialog(
    animationStyle: AppMotion.dialogStyle(context),
    useRootNavigator: false,
    context: context,
    builder: (BuildContext context) {
      return AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: <Widget>[
          TextButton(
            child: Text(locals.cancel),
            onPressed: () {
              //Put your code here which you want to execute on Cancel button click.
              Navigator.of(context).pop();
            },
          ),
          TextButton(
            child: Text(locals.ok),
            onPressed: () {
              onOk();
              Navigator.of(context).pop();
            },
          ),
        ],
      );
    },
  );
}

Future<void> showTvAlertdialog(
    BuildContext context, String title, List<Widget> body) {
  var locals = AppLocalizations.of(context)!;
  return showTvDialog(context: context, builder: (context) => body, actions: [
    TvButton(
      autofocus: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16),
        child: Text(locals.ok),
      ),
      onPressed: (context) {
        Navigator.of(context).pop();
      },
    )
  ]);
}

Future<void> showTvDialog(
    {required BuildContext context,
    String? title,
    required List<Widget> Function(BuildContext context) builder,
    required List<Widget> actions}) {
  var textTheme = Theme.of(context).textTheme;

  return Navigator.of(context).push<void>(MaterialPageRoute<void>(
    builder: (context) {
      ColorScheme colors = Theme.of(context).colorScheme;
      return Scaffold(
        body: TvOverscan(
          child: Column(children: [
            if (title != null)
              Text(title,
                  style: textTheme.titleLarge?.copyWith(color: colors.primary)),
            Expanded(
              child: ListView(
                children: builder(context),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: actions
                  .map((e) => Padding(
                        padding: const EdgeInsets.all(16),
                        child: e,
                      ))
                  .toList(),
            )
          ]),
        ),
      );
    },
  ));
}

Country getCountryFromCode(String code) {
  return countryCodes.firstWhere((element) => element.code == code,
      orElse: () => Country('US', 'United States of America'));
}

KeyEventResult onTvSelect(
    KeyEvent event, BuildContext context, Function(BuildContext context) func) {
  if (event is KeyUpEvent) {
    log.fine('onTvSelect, ${event.logicalKey}, $event');
    if (isOk(event.logicalKey, physicalKeyboardKey: event.physicalKey)) {
      func(context);
      return KeyEventResult.handled;
    }
  }

  return KeyEventResult.ignored;
}

Brightness resolveThemeBrightness(BuildContext context, ThemeMode mode) =>
    switch (mode) {
      ThemeMode.dark => Brightness.dark,
      ThemeMode.light => Brightness.light,
      ThemeMode.system => MediaQuery.platformBrightnessOf(context),
    };

ColorScheme getColorSchemeOutsideOfMaterial(BuildContext context,
        {required ColorScheme dark, required ColorScheme light}) =>
    resolveThemeBrightness(
                context, context.read<SettingsCubit>().state.themeMode) ==
            Brightness.dark
        ? dark
        : light;

SystemUiOverlayStyle getUiOverlayStyle(BuildContext context,
    {required ColorScheme dark, required ColorScheme light}) {
  var colorScheme =
      getColorSchemeOutsideOfMaterial(context, dark: dark, light: light);

  return SystemUiOverlayStyle(
      systemNavigationBarColor: colorScheme.surface,
      systemNavigationBarIconBrightness:
          colorScheme.brightness == Brightness.dark
              ? Brightness.light
              : Brightness.dark,
      statusBarColor: colorScheme.surface,
      statusBarIconBrightness: colorScheme.brightness == Brightness.dark
          ? Brightness.light
          : Brightness.dark);
}

List<Video> filteredVideos(List<Video> videos) =>
    videos.where((element) => !element.filterHide).toList();

String getWeekdayName(int weekday) {
  final DateTime now = DateTime.now().toLocal();
  final int diff = now.weekday - weekday; // weekday is our 1-7 ISO value
  DateTime udpatedDt;
  if (diff > 0) {
    udpatedDt = now.subtract(Duration(days: diff));
  } else if (diff == 0) {
    udpatedDt = now;
  } else {
    udpatedDt = now.add(Duration(days: diff * -1));
  }
  final String weekdayName = DateFormat('EEEE').format(udpatedDt);
  return weekdayName;
}

TimeOfDay timeStringToTimeOfDay(String time) {
  var split = time.split(":");
  return TimeOfDay(hour: int.parse(split[0]), minute: int.parse(split[1]));
}

Orientation getOrientation() {
  return (WidgetsBinding.instance.platformDispatcher.implicitView?.physicalSize
                  .aspectRatio ??
              1) >
          1
      ? Orientation.landscape
      : Orientation.portrait;
}

Size getFractionOfAvailableSpace(BuildContext context, double fraction) {
  var size = MediaQuery.of(context).size;
  return Size(size.width * fraction, size.height * fraction);
}

Future<T?> showSafeModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool enableDrag = true,
  bool isDismissible = true,
  Color? backgroundColor,
  double? elevation,
  ShapeBorder? shape,
  bool? showDragHandle,
  Clip? clipBehavior,
  RouteSettings? routeSettings,
}) {
  return showModalBottomSheet<T>(
    sheetAnimationStyle:
        AppMotion.allowsMovement(context) ? null : AnimationStyle.noAnimation,
    context: context,
    builder: (context) => SafeArea(child: builder(context)),
    useSafeArea: true, // ✅ Always enforced
    isScrollControlled: isScrollControlled,
    enableDrag: enableDrag,
    isDismissible: isDismissible,
    backgroundColor: backgroundColor,
    showDragHandle: showDragHandle,
    elevation: elevation,
    shape: shape,
    clipBehavior: clipBehavior,
    routeSettings: routeSettings,
  );
}
