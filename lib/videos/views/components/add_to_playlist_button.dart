import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/videos/states/add_to_playlist.dart';
import 'package:clipious/videos/models/video.dart';

import '../../../app/states/app.dart';
import 'add_to_playlist_dialog.dart';

enum AddToPlayListButtonType {
  appBar,
  modalSheet,
}

const buttonScaleOffset = 0.8;

class AddToPlayListButton extends StatelessWidget {
  final String videoId;
  final Video? video;
  final AddToPlayListButtonType type;
  final Function? afterAdd;
  final bool inPlayer;

  const AddToPlayListButton(
      {super.key,
      required this.videoId,
      this.video,
      this.type = AddToPlayListButtonType.appBar,
      this.afterAdd,
      this.inPlayer = false});

  Future<void> showAddToPlaylistDialog(BuildContext context) async {
    var cubit = context.read<AddToPlaylistCubit>();
    final added = await AddToPlaylistDialog.showForVideo(context, cubit,
        inPlayer: inPlayer);
    if (added == true && context.mounted) afterAdd?.call();
  }

  @override
  Widget build(BuildContext context) {
    var colors = Theme.of(context).colorScheme;
    var textTheme = Theme.of(context).textTheme;
    var locals = AppLocalizations.of(context)!;

    final session =
        context.select((AppCubit? app) => app?.state.sessionRevision);
    return BlocProvider(
      key: ValueKey((session, videoId)),
      create: (BuildContext context) =>
          AddToPlaylistCubit(AddToPlaylistController(videoId), video: video),
      child: BlocBuilder<AddToPlaylistCubit, AddToPlaylistController>(
          builder: (context, state) {
        var cubit = context.read<AddToPlaylistCubit>();
        return switch (type) {
          (AddToPlayListButtonType.modalSheet) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedCrossFade(
                  crossFadeState: state.loading
                      ? CrossFadeState.showSecond
                      : CrossFadeState.showFirst,
                  firstChild: IconButton.filledTonal(
                      onPressed: () => showAddToPlaylistDialog(context),
                      icon: const Icon(Icons.playlist_add)),
                  secondChild: FilledButton.tonal(
                      style: ButtonStyle(
                          shape: WidgetStateProperty.all(const CircleBorder())),
                      onPressed: () {},
                      child: const SizedBox(
                          height: 10,
                          width: 10,
                          child: MotionLoadingIndicator(
                              child: CircularProgressIndicator(
                            strokeWidth: 1,
                          )))),
                  duration: AppMotion.duration(context),
                  firstCurve: Curves.easeInOutQuad,
                  secondCurve: Curves.easeInOutQuad,
                  sizeCurve: Curves.easeInOutQuad,
                ),
                Text(locals.addToPlaylist)
              ],
            ),
          (AddToPlayListButtonType.appBar) => Row(
              children: [
                IconButton(
                  onPressed: state.loading
                      ? () {}
                      : () => AddToPlaylistDialog.toggleLike(context, cubit,
                          inPlayer: inPlayer),
                  icon: state.isVideoLiked
                      ? const Icon(Icons.favorite)
                      : const Icon(Icons.favorite_border),
                )
                    .animate(target: state.loading ? 0 : 1)
                    .fade(begin: 0.2, duration: AppMotion.fadeDuration(context))
                    .scale(
                        begin:
                            const Offset(buttonScaleOffset, buttonScaleOffset),
                        duration: AppMotion.duration(context),
                        curve: Curves.easeInOutQuad),
                Stack(
                  children: [
                    IconButton(
                      style: ButtonStyle(
                          padding: WidgetStateProperty.all<EdgeInsets>(
                              EdgeInsets.zero)),
                      onPressed: state.loading
                          ? () {}
                          : () => showAddToPlaylistDialog(context),
                      icon: const Icon(
                        Icons.add,
                      ),
                    )
                        .animate(target: state.loading ? 0 : 1)
                        .fade(
                          begin: 0.2,
                          duration: AppMotion.fadeDuration(context),
                        )
                        .scale(
                            begin: const Offset(
                                buttonScaleOffset, buttonScaleOffset),
                            duration: AppMotion.duration(context),
                            curve: Curves.easeInOutQuad),
                    state.playListCount > 0
                        ? Positioned(
                            top: 1,
                            right: 1,
                            child: GestureDetector(
                              onTap: () => showAddToPlaylistDialog(context),
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                    color: colors.secondaryContainer,
                                    shape: BoxShape.circle),
                                child: Text(
                                  state.loading
                                      ? '-'
                                      : state.playListCount.toString(),
                                  style: textTheme.labelSmall,
                                ),
                              )
                                  .animate(target: state.loading ? 0 : 1)
                                  .fade(
                                    begin: 0.2,
                                    duration: AppMotion.fadeDuration(context),
                                  )
                                  .scale(
                                      begin: const Offset(
                                          buttonScaleOffset, buttonScaleOffset),
                                      duration: AppMotion.duration(context),
                                      curve: Curves.easeInOutQuad),
                            ),
                          )
                        : const SizedBox.shrink()
                  ],
                )
              ],
            )
        };
      }),
    );
  }
}
