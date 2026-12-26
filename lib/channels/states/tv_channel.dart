import 'package:clipious/utils/motion.dart';
import 'package:bloc/bloc.dart';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';

part 'tv_channel.freezed.dart';

class TvChannelCubit extends Cubit<TvChannelController> {
  final ScrollController scrollController = ScrollController();
  final GlobalKey videosTitle = GlobalKey();
  final GlobalKey shortTitle = GlobalKey();
  final GlobalKey streamTitle = GlobalKey();

  TvChannelCubit(super.initialState) {
    scrollController.addListener(onScroll);
  }

  @override
  Future<void> close() {
    scrollController.dispose();
    return super.close();
  }

  void scrollToTop(BuildContext context, bool scroll) {
    if (scroll) {
      AppMotion.scrollTo(context, scrollController, 0,
          duration: animationDuration ~/ 2);
    }
  }

  // Empty continuation pages leave previously populated shelves visible.
  void setHasPlaylists(bool value) {
    if (value && !state.hasPlaylist) emit(state.copyWith(hasPlaylist: true));
  }

  void setHasStreams(bool value) {
    if (value && !state.hasStreams) emit(state.copyWith(hasStreams: true));
  }

  void setHasVideos(bool value) {
    if (value && !state.hasVideos) emit(state.copyWith(hasVideos: true));
  }

  void setHasShorts(bool value) {
    if (value && !state.hasShorts) emit(state.copyWith(hasShorts: true));
  }

  void scrollTo(GlobalKey key, bool focus) {
    if (key.currentContext != null && focus) {
      Scrollable.ensureVisible(key.currentContext!,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          duration: AppMotion.duration(key.currentContext!),
          curve: Curves.easeInOutQuad);
    }
  }

  void onScroll() {
    final showBackground = scrollController.offset != 0;
    if (state.showBackground != showBackground) {
      emit(state.copyWith(showBackground: showBackground));
    }
  }
}

@freezed
sealed class TvChannelController with _$TvChannelController {
  const factory TvChannelController({
    @Default(false) bool showBackground,
    @Default(false) bool hasShorts,
    @Default(false) bool hasVideos,
    @Default(false) bool hasStreams,
    @Default(false) bool hasPlaylist,
  }) = _TvChannelController;
}
