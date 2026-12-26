import 'package:bloc/bloc.dart';

import '../../channels/models/channel.dart';
import '../../extensions.dart';
import '../../globals.dart';
import '../models/db/video_filter.dart';

typedef FilterGroup = MapEntry<String?, List<VideoFilter>>;
typedef VideoFilterState = List<FilterGroup>;

/// A filter stores its own channel ID. Resolving its name is optional and
/// must not count as a visit to a subscribed channel.
Future<Channel?> lookupFilterChannel(String id) async {
  try {
    final api = service;
    final session = api.sessionRevision;
    final channel = await api.getChannel(id, saveLastSeen: false);
    if (identical(service, api) &&
        session == api.sessionRevision &&
        channel.author.trim().isNotEmpty &&
        (channel.authorId == id || '/channel/${channel.authorId}' == id)) {
      return channel;
    }
  } catch (_) {
    // Offline and removed channels remain identifiable by ID.
  }
  return null;
}

class VideoFilterCubit extends Cubit<VideoFilterState> {
  VideoFilterCubit() : super(const []) {
    refreshFilters();
  }

  final _channels = <String, Future<Channel?>>{};
  var _session = (db.profileId, service.sessionRevision);

  Future<Channel?> channelFor(String id) => _channels.putIfAbsent(id, () {
        final lookup = lookupFilterChannel(id);
        lookup.then((channel) {
          if (channel == null && _channels[id] == lookup) _channels.remove(id);
        });
        return lookup;
      });

  void refreshFilters() {
    if (isClosed) return;
    final session = (db.profileId, service.sessionRevision);
    if (_session != session) {
      _session = session;
      _channels.clear();
    }
    final groups = db.getAllFilters().groupBy(
        (filter) => filter.channelId == 'all' ? null : filter.channelId);
    _channels.removeWhere((id, _) => !groups.containsKey(id));
    emit(groups.entries.sortBy((group) => group.key ?? ''));
  }
}
