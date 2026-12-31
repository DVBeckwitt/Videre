import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/notifications.dart'
    show useDesktopNotifications;
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/channel_notifications.dart';
import 'package:clipious/settings/views/components/playlist_notifications.dart';
import 'package:clipious/settings/views/components/settings_page.dart';
import 'package:settings_ui/settings_ui.dart';

@RoutePage()
class NotificationSettingsScreen extends StatelessWidget {
  const NotificationSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    final tabs = TabBar(tabs: [
      Tab(icon: const Icon(Icons.people), text: locals.channels),
      Tab(icon: const Icon(Icons.playlist_play), text: locals.playlists),
    ]);
    return buildSettingsPage(context,
        title: locals.notifications,
        body: (context, cubit, state, theme) => DefaultTabController(
              length: 2,
              child: NestedScrollView(
                headerSliverBuilder: (context, _) => [
                  SliverToBoxAdapter(
                      child: SettingsList(
                    lightTheme: theme,
                    darkTheme: theme,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    sections: [
                      SettingsSection(
                        tiles: [
                          SettingsTile.switchTile(
                            initialValue: state.backgroundNotifications,
                            onToggle: (enabled) async {
                              final result = await cubit
                                  .setBackgroundNotifications(enabled);
                              if (context.mounted &&
                                  useDesktopNotifications &&
                                  result ==
                                      EnableBackGroundNotificationResponse
                                          .notificationsNotAllowed) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                        content: Text(locals
                                            .desktopNotificationsUnavailable)));
                              }
                            },
                            title: Text(locals.notifications),
                            description: Text(useDesktopNotifications
                                ? locals.desktopNotificationsDescription
                                : locals.enableNotificationDescriptions),
                          ),
                          CustomSettingsTile(
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(
                                start: 24,
                                end: 24,
                                bottom: 19,
                                top: 19,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      locals.notificationFrequencySettingsTitle,
                                      style: TextStyle(
                                        color: theme.settingsTileTextColor,
                                        fontSize: 18,
                                        fontWeight: FontWeight.w400,
                                      )),
                                  Text(
                                      locals
                                          .notificationFrequencySettingsDescription,
                                      style: TextStyle(
                                          color:
                                              theme.tileDescriptionTextColor)),
                                  _frequencySlider(
                                    locals,
                                    state.backgroundNotificationFrequency,
                                    state.backgroundNotifications
                                        ? cubit.setBackgroundCheckFrequency
                                        : null,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SettingsTile.switchTile(
                            enabled: state.backgroundNotifications,
                            initialValue: state.subscriptionNotifications,
                            onToggle: cubit.setSubscriptionsNotifications,
                            title: Text(locals.subscriptionNotification),
                            description: Text(
                                locals.subscriptionNotificationDescription),
                          ),
                        ],
                      ),
                    ],
                  )),
                  SliverToBoxAdapter(
                      child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(locals.otherNotifications,
                        textAlign: TextAlign.center),
                  )),
                  SliverOverlapAbsorber(
                    handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                        context),
                    sliver: PinnedHeaderSliver(
                        child: Material(
                      color: Theme.of(context).colorScheme.surface,
                      child: tabs,
                    )),
                  ),
                ],
                body: Padding(
                  padding: EdgeInsets.only(top: tabs.preferredSize.height),
                  child: const TabBarView(children: [
                    _NotificationTab(child: ChannelNotificationList()),
                    _NotificationTab(child: PlaylistNotificationList()),
                  ]),
                ),
              ),
            ));
  }

  Widget _frequencySlider(
      AppLocalizations locals, int hours, ValueChanged<int>? save) {
    // Older schedules can exceed the slider range. Keep the actual interval
    // visible and persist only a new choice, once the gesture finishes.
    return StatefulBuilder(builder: (context, setState) {
      final label = locals.notificationFrequencySliderLabel(hours.toString());
      return Row(children: [
        Expanded(
          child: Slider(
            value: hours.clamp(1, 24).toDouble(),
            min: 1,
            max: 24,
            divisions: 23,
            label: label,
            onChanged: save == null
                ? null
                : (value) => setState(() => hours = value.round()),
            onChangeEnd: save == null ? null : (value) => save(value.round()),
          ),
        ),
        Text(label),
      ]);
    });
  }
}

class _NotificationTab extends StatefulWidget {
  const _NotificationTab({required this.child});
  final Widget child;

  @override
  State<_NotificationTab> createState() => _NotificationTabState();
}

class _NotificationTabState extends State<_NotificationTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
