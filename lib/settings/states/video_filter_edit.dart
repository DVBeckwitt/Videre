import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/cupertino.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:logging/logging.dart';

import '../../channels/models/channel.dart';
import '../models/db/video_filter.dart';

part 'video_filter_edit.freezed.dart';

final log = Logger('Video Filter Edit Controller');

class VideoFilterEditCubit extends Cubit<VideoFilterEditState> {
  late final TextEditingController valueController;

  VideoFilterEditCubit(super.initialState) {
    valueController = TextEditingController(text: state.filter?.value ?? '');
    _ensureFilter();
    final id = state.filter?.channelId;
    if (id != null) unawaited(_loadChannel(id));
  }

  // The filter owns the channel ID. Its display name is optional, even offline.
  String? get channelLabel => state.channel?.author ?? state.filter?.channelId;

  Future<void> _loadChannel(String id) async {
    final Channel channel;
    try {
      channel = await service.getChannel(id, saveLastSeen: false);
    } catch (_) {
      return;
    }
    if (isClosed ||
        state.filter?.channelId != id ||
        state.channel != null ||
        (channel.authorId != id && '/channel/${channel.authorId}' != id)) {
      return;
    }
    emit(state.copyWith(channel: channel));
  }

  @override
  Future<void> close() {
    valueController.dispose();
    return super.close();
  }

  void _ensureFilter() {
    var filter = state.filter?.copyWith();
    filter ??= VideoFilter(value: "");
    if (filter.daysOfWeek.isEmpty) {
      filter.daysOfWeek = wholeWeek;
    }

    if (filter.startTime.isEmpty) {
      filter.startTime = defaultStartTime;
    }
    if (filter.endTime.isEmpty) {
      filter.endTime = defaultEndTime;
    }
    emit(state.copyWith(filter: filter));
  }

  void setType(FilterType? value) {
    var filter = state.filter?.copyWith();
    if (value != null) {
      filter?.type = value;
      filter?.operation = null;
      filter?.value = '';
    }

    emit(state.copyWith(filter: filter));
  }

  List<FilterOperation> getAvailableOperations() {
    switch (state.filter?.type) {
      case FilterType.title:
      case FilterType.channelName:
        return [FilterOperation.contain, FilterOperation.notContain];
      case FilterType.length:
        return [FilterOperation.lowerThan, FilterOperation.higherThan];
      default:
        return [];
    }
  }

  void setOperation(FilterOperation? value) {
    var filter = state.filter?.copyWith();
    if (value != null) {
      filter?.operation = value;
    }

    emit(state.copyWith(filter: filter));
  }

  void valueChanged(String value) {
    var filter = state.filter?.copyWith();
    filter?.value = value;
    log.fine('Filter value changed: $value');
    emit(state.copyWith(filter: filter));
  }

  bool isFilterValid() {
    return (state.filter != null &&
            state.filter?.channelId != null &&
            (state.filter?.filterAll ?? false)) ||
        (state.filter != null &&
            state.filter?.type != null &&
            state.filter?.operation != null &&
            (state.filter?.value ?? '').isNotEmpty);
  }

  bool _saving = false;

  Future<bool> onSave() async {
    final filter = state.filter;
    if (_saving || isClosed || filter == null) return false;
    _saving = true;
    try {
      await db.saveFilter(filter);
      return !isClosed && identical(filter, state.filter);
    } finally {
      _saving = false;
    }
  }

  Future<List<Channel>> searchChannel(String query) async {
    if (query.trim() == '') return [];
    var searchResults = await service.search(query,
        type: SearchType.channel, page: state.searchPage);
    return searchResults.channels;
  }

  bool isNumberValue() {
    switch (state.filter?.operation) {
      case FilterOperation.higherThan:
      case FilterOperation.lowerThan:
        return true;
      default:
        return false;
    }
  }

  void selectChannel(Channel? value) {
    var filter = state.filter?.copyWith();
    filter?.channelId = value?.authorId;
    if (value == null) filter?.filterAll = false;
    emit(state.copyWith(channel: value, filter: filter));
  }

  void channelHideAll(bool? value) {
    var filter = state.filter?.copyWith();
    filter?.filterAll = value ?? false;
    emit(state.copyWith(filter: filter));
  }

  void channelClear() => selectChannel(null);

  set showDateSettings(bool show) {
    var filter = state.filter?.copyWith();
    if (!show) {
      filter?.daysOfWeek = wholeWeek;
      filter?.startTime = defaultStartTime;
      filter?.endTime = defaultEndTime;
    }
    emit(state.copyWith(showDateSettings: show, filter: filter));
  }

  void hideOnFilteredChanged(bool value) {
    var filter = state.filter?.copyWith();
    filter?.hideFromFeed = value;
    emit(state.copyWith(filter: filter));
  }

  toggleDay(int e) {
    var days = List.of(state.filter?.daysOfWeek ?? wholeWeek);
    if (days.contains(e)) {
      if (days.length >= 2) days.remove(e);
    } else {
      days.add(e);
    }
    var filter = state.filter?.copyWith();
    filter?.daysOfWeek = days;
    emit(state.copyWith(filter: filter));
  }

  bool get showDateSettings =>
      state.showDateSettings ||
      (state.filter?.daysOfWeek.length ?? wholeWeek.length) !=
          wholeWeek.length ||
      (state.filter?.startTime ?? defaultStartTime) != defaultStartTime ||
      (state.filter?.endTime ?? defaultEndTime) != defaultEndTime;

  setStartTime(String newTime) {
    var comparison = newTime.compareTo(state.filter?.endTime ?? defaultEndTime);
    if (comparison < 0) {
      var filter = state.filter?.copyWith();
      filter?.startTime = newTime;
      emit(state.copyWith(filter: filter));
    }
  }

  setEndTime(String newTime) {
    var comparison =
        newTime.compareTo(state.filter?.startTime ?? defaultStartTime);
    if (comparison > 0) {
      var filter = state.filter?.copyWith();
      filter?.endTime = newTime;
      emit(state.copyWith(filter: filter));
    }
  }
}

@freezed
sealed class VideoFilterEditState with _$VideoFilterEditState {
  const factory VideoFilterEditState({
    VideoFilter? filter,
    @Default(1) int searchPage,
    Channel? channel,
    @Default([]) List<Channel> channelResults,
    @Default(false) showDateSettings,
  }) = _VideoFilterEditState;
}
