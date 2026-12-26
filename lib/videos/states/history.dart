import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/server.dart';

import '../../utils/models/paginated_list.dart';
import '../models/db/history_video_cache.dart';
import '../models/video.dart';

part 'history.freezed.dart';

class HistoryPages extends PageBasedPaginatedList<String> {
  final HistorySource source;

  HistoryPages(this.source, {Server? account})
      : super(
            maxResults: 20,
            getItemsFunc: (page, size) =>
                source.page(page, size, account: account));

  @override
  Future<List<String>> refresh() async {
    if (source == HistorySource.server) return super.refresh();
    // Each local read sorts the entire history. Refresh the visible prefix
    // from one snapshot, including a short or empty last page after deletion.
    final limit = page * maxResults;
    final rows = await source.page(1, limit);
    hasMore = rows.length >= limit;
    if (!hasMore) page = rows.length ~/ maxResults + 1;
    return rows;
  }

  // New watches can move page boundaries, but each visible row needs one key.
  @override
  List<String> visibleItems(List<String> items) => items.toSet().toList();
}

enum HistorySource {
  video(PlaybackHistoryOrigin.video),
  music(PlaybackHistoryOrigin.music),
  device(null),
  server(null);

  final PlaybackHistoryOrigin? origin;
  const HistorySource(this.origin);

  /// Prefer account history when it becomes available, until the viewer picks
  /// another source. A gateway key by itself grants no account history.
  static HistorySource forView(HistorySource? selection,
      {required bool music, required bool signedIn}) {
    if (music) return HistorySource.music;
    if (selection == null || selection == HistorySource.server) {
      return signedIn ? HistorySource.server : HistorySource.video;
    }
    return selection;
  }

  String label(AppLocalizations locals) => switch (this) {
        video => locals.videoPlaybackHistory,
        music => locals.musicPlaybackHistory,
        device => locals.combinedDeviceHistory,
        server => locals.combinedServerHistory,
      };

  Future<List<String>> page(int page, int maxResults, {Server? account}) =>
      switch (this) {
        device => service.getLocalHistoryPage(page, maxResults),
        server => service.getServerHistoryPage(
            account ?? (throw StateError('No server history account')),
            page,
            maxResults),
        _ => service.getPlaybackHistoryPage(origin!, page, maxResults),
      };

  HistoryVideoCache? cached(String id) {
    final row = origin == null
        ? db.getHistoryVideoByVideoId(id)
        : db.getPlaybackHistoryVideo(origin!, id);
    return this == server && row?.publicRecording == false ? null : row;
  }

  bool opensMusic(Video entry, HistoryVideoCache? cached) {
    final section = origin ?? (this == device ? cached?.origin : null);
    return section == null
        ? entry.musicMetadata != null
        : section == PlaybackHistoryOrigin.music;
  }
}

class HistoryCubit extends Cubit<void> {
  final ItemListCubit<String> historyListCubit;
  final HistorySource source;

  HistoryCubit(super.initialState, this.historyListCubit,
      {required this.source});

  Future<void> remove({String? videoId, Server? account}) async {
    final owner = db.forProfile(db.profileId);
    switch (source) {
      case HistorySource.device:
        await (videoId == null
            ? owner.clearLocalHistory()
            : owner.deleteLocalHistory(videoId));
      case HistorySource.server:
        if (account == null) throw StateError('No server history account');
        await service.deleteServerHistory(account, videoId: videoId);
      case HistorySource.video:
      case HistorySource.music:
        await (videoId == null
            ? owner.clearPlaybackHistory(source.origin!)
            : owner.deletePlaybackHistory(source.origin!, videoId));
    }
    if (source != HistorySource.server) playbackHistoryRevision.value++;
    if (!isClosed) await historyListCubit.refreshItems();
  }
}

class HistoryItemCubit extends Cubit<HistoryItemState> {
  final HistorySource source;
  final Server? historyAccount;
  bool _loading = false;

  HistoryItemCubit(super.initialState,
      {this.source = HistorySource.device, this.historyAccount}) {
    onReady();
  }

  void onReady() {
    getVideo();
  }

  Future<void> getVideo() async {
    if (isClosed || _loading) return;
    _loading = true;
    emit(state.copyWith(loading: true));
    try {
      // Rendering server history must never create a local watch entry.
      final origin = source.origin;
      final cachedVid = origin == null
          ? await HistoryVideoCache.fromVideoIdToVideo(state.videoId,
              cacheFetched: false,
              historyAccount: source == HistorySource.server
                  ? historyAccount ??
                      (throw StateError('No server history account'))
                  : null)
          : db.getPlaybackHistoryVideo(origin, state.videoId);
      if (!isClosed) emit(state.copyWith(cachedVid: cachedVid, loading: false));
    } catch (_) {
      if (!isClosed) emit(state.copyWith(cachedVid: null, loading: false));
    } finally {
      _loading = false;
    }
  }
}

@freezed
sealed class HistoryItemState with _$HistoryItemState {
  const factory HistoryItemState(
      {required String videoId,
      @Default(true) bool loading,
      HistoryVideoCache? cachedVid}) = _HistoryItemState;
}
