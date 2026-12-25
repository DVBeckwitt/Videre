import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:logging/logging.dart';

import '../../content_filter/community_models.dart' show normalizeChannelId;
import '../../globals.dart';
import '../models/channel.dart';

part 'channel.freezed.dart';

class ChannelCubit extends Cubit<ChannelController> {
  Future<void>? _load;

  ChannelCubit(super.initialState) {
    onReady();
  }

  Future<void> onReady() =>
      _load ??= _loadChannel().whenComplete(() => _load = null);

  Future<void> _loadChannel() async {
    if (isClosed) return;
    emit(state.copyWith(loading: true, hasError: false));
    try {
      final id = normalizeChannelId(state.channelId);
      final channel = await service.getChannel(id ?? state.channelId);
      if (id != null && normalizeChannelId(channel.authorId) != id) {
        throw const FormatException('Unexpected channel profile');
      }
      if (!isClosed) emit(state.copyWith(channel: channel, loading: false));
    } catch (error, stackTrace) {
      Logger('Channel').warning('Could not load channel', error, stackTrace);
      if (!isClosed) emit(state.copyWith(loading: false, hasError: true));
    }
  }

  void onSortByChanged(ChannelSortBy newValue) {
    emit(state.copyWith(sortBy: newValue));
  }
}

extension ChannelTabs on ChannelController {
  // A channel ID (including /channel/UC…) is sufficient for the tab endpoints.
  // Other route values must first resolve through the profile request.
  String? get tabChannelId =>
      normalizeChannelId(channelId) ?? channel?.authorId;
}

@freezed
sealed class ChannelController with _$ChannelController {
  const factory ChannelController(
          {required String channelId,
          Channel? channel,
          @Default(true) bool loading,
          @Default(false) bool hasError,
          @Default(ChannelSortBy.newest) ChannelSortBy sortBy}) =
      _ChannelController;
}
