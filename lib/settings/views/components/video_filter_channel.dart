import 'package:clipious/utils/motion.dart';
import 'package:clipious/globals.dart';
import 'package:auto_route/auto_route.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/video_filter.dart';
import 'package:clipious/settings/views/components/video_filter_item.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../utils/models/image_object.dart';
import '../../models/db/video_filter.dart';
import '../tv/screens/settings.dart' show SettingsTile, SettingsTitle;

class VideoFilterChannel extends StatelessWidget {
  final FilterGroup group;
  final bool television;

  const VideoFilterChannel(
      {super.key, required this.group, this.television = false});

  Future<void> editFilter(BuildContext context, VideoFilter filter) async {
    final cubit = context.read<VideoFilterCubit>();
    final router = AutoRouter.of(context);
    if (television) {
      await router.push(TvFilterEditSettingsRoute(
          channelId: filter.channelId, filter: filter));
    } else {
      await router.push(
          VideoFilterSetupRoute(channelId: filter.channelId, filter: filter));
    }
    cubit.refreshFilters();
  }

  Future<void> confirmDelete(BuildContext context, VideoFilter filter) async {
    final filterCubit = context.read<VideoFilterCubit>();
    final profile = db.profileId;
    final locals = AppLocalizations.of(context)!;
    final remove = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (dialogContext) => AlertDialog(
        title: Text(locals.delete),
        content: Text(filter.localizedLabel(locals, context)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(locals.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(locals.delete),
          ),
        ],
      ),
    );
    if (remove == true &&
        context.mounted &&
        !filterCubit.isClosed &&
        db.profileId == profile) {
      await db.deleteFilter(filter);
      filterCubit.refreshFilters();
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final id = group.key;
    final lookup =
        id == null ? null : context.read<VideoFilterCubit>().channelFor(id);
    final heading = FutureBuilder(
      key: ObjectKey(lookup),
      future: lookup,
      builder: (context, snapshot) {
        final channel = snapshot.data;
        final label = channel?.author ?? id ?? locals.videoFilterAllChannels;
        final loading = snapshot.connectionState == ConnectionState.waiting;
        const spinner = SizedBox.square(
            dimension: 20,
            child: MotionLoadingIndicator(
                child: CircularProgressIndicator(strokeWidth: 1)));
        if (television) {
          return loading ? spinner : SettingsTitle(title: label);
        }
        return Padding(
          padding: const EdgeInsets.all(8),
          child: Row(children: [
            if (loading)
              const Padding(padding: EdgeInsets.only(right: 8), child: spinner)
            else if (channel != null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Thumbnail(
                  thumbnails: ImageObject.getThumbnailUrlsByPreferredOrder(
                      channel.authorThumbnails),
                  width: 20,
                  height: 20,
                  decoration:
                      BoxDecoration(borderRadius: BorderRadius.circular(20)),
                ),
              ),
            Expanded(
                child: Text(label,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.primary))),
          ]),
        );
      },
    );
    if (television) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        heading,
        for (final filter in group.value)
          SettingsTile(
              key: ValueKey(filter.uuid),
              title: filter.localizedLabel(locals, context),
              onSelected: (context) => editFilter(context, filter)),
      ]);
    }
    return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(children: [
          heading,
          for (final filter in group.value)
            InkWell(
                key: ValueKey('filter-${filter.uuid}'),
                onTap: () => editFilter(context, filter),
                onLongPress: () => confirmDelete(context, filter),
                child: VideoFilterItem(filter: filter)),
        ]));
  }
}
