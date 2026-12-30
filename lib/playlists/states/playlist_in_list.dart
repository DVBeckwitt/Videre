import 'package:bloc/bloc.dart';

import '../../globals.dart';
import '../models/playlist.dart';
import '../models/playlist_reference.dart';

class PlaylistInListCubit extends Cubit<Playlist> {
  final PlaylistReference? reference;
  final PlaylistReference? bookmarkOwner;

  PlaylistInListCubit(super.initialState,
      {this.reference, this.bookmarkOwner}) {
    getThumbnailsFromYoutube();
  }

  static bool needsPreview(Playlist playlist, PlaylistReference? reference,
      PlaylistReference? bookmarkOwner) {
    if (playlist.videoCount <= 0) return false;
    if (reference == null) return playlist.videos.isEmpty;
    if (reference.kind != PlaylistSourceKind.public ||
        bookmarkOwner == null ||
        bookmarkOwner.kind != PlaylistSourceKind.account ||
        bookmarkOwner.playlistId != playlist.playlistId) {
      return false;
    }
    final server = bookmarkOwner.artworkServer(db);
    return server != null &&
        !playlist.videos.any((video) => hasPlaylistArtwork(video, server));
  }

  Future<void> getThumbnailsFromYoutube() async {
    if (!needsPreview(state, reference, bookmarkOwner)) return;
    try {
      final playlist = await service.getPublicPlaylists(state.playlistId,
          saveLastSeen: false,
          serverOverride: bookmarkOwner?.resolveServer(db));
      if (!isClosed && playlist.playlistId == state.playlistId) emit(playlist);
    } catch (_) {
      // Metadata failure must not remove the playlist or escape the widget.
    }
  }
}
