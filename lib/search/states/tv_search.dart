import 'package:bloc/bloc.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../models/search_type.dart';

typedef TvSearchState = ({
  Object? scope,
  bool hasVideos,
  bool hasChannels,
  bool hasPlaylists,
});

class TvSearchCubit extends Cubit<TvSearchState> {
  final FocusNode resultFocus = FocusNode();
  final FocusNode searchFocus = FocusNode();
  final ScrollController scrollController = ScrollController();

  static const _empty = (
    scope: null,
    hasVideos: false,
    hasChannels: false,
    hasPlaylists: false,
  );

  TvSearchCubit() : super(_empty);

  @override
  Future<void> close() {
    resultFocus.dispose();
    searchFocus.dispose();
    scrollController.dispose();
    return super.close();
  }

  KeyEventResult handleResultScopeKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent && event.logicalKey == LogicalKeyboardKey.goBack) {
      searchFocus.requestFocus();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  TvSearchState resultsFor(Object scope) =>
      scope == state.scope ? state : _empty;

  void setHeading(Object scope, SearchType type, bool visible) {
    if (isClosed) return;
    final current = resultsFor(scope);
    // Equal sections in consecutive queries still need a fresh notification.
    emit((
      scope: scope,
      hasVideos: type == SearchType.video ? visible : current.hasVideos,
      hasChannels: type == SearchType.channel ? visible : current.hasChannels,
      hasPlaylists:
          type == SearchType.playlist ? visible : current.hasPlaylists,
    ));
  }
}
