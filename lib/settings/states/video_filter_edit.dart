import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/cupertino.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/search/models/search_type.dart';

import '../../channels/models/channel.dart';
import '../models/db/video_filter.dart';
import 'video_filter.dart' show lookupFilterChannel;

part 'video_filter_edit.freezed.dart';

class VideoFilterEditCubit extends Cubit<VideoFilterEditState> {
  late final TextEditingController valueController;

  VideoFilterEditCubit(super.initialState) {
    _ensureFilter();
    valueController = TextEditingController(text: state.filter?.value ?? '')
      ..addListener(_readValue);
    final id = state.filter?.channelId;
    if (id != null) unawaited(_loadChannel(id));
  }

  // The filter owns the channel ID. Its display name is optional, even offline.
  String? get channelLabel => state.channel?.author ?? state.filter?.channelId;

  Future<void> _loadChannel(String id) async {
    final channel = await lookupFilterChannel(id);
    if (channel != null &&
        !isClosed &&
        state.filter?.channelId == id &&
        state.channel == null) {
      emit(state.copyWith(channel: channel));
    }
  }

  @override
  Future<void> close() {
    valueController.dispose();
    return super.close();
  }

  void _ensureFilter() {
    final filter = state.filter?.copyWith() ?? VideoFilter(value: '');
    if (filter.daysOfWeek.isEmpty) {
      filter.daysOfWeek = wholeWeek;
    }

    if (!VideoFilter.isClockTime(filter.startTime)) {
      filter.startTime = defaultStartTime;
    }
    if (!VideoFilter.isClockTime(filter.endTime)) {
      filter.endTime = defaultEndTime;
    }
    emit(state.copyWith(filter: filter));
  }

  void setType(FilterType? value) {
    if (value == null || state.filter?.type == value) return;
    emit(state.copyWith(
        filter:
            state.filter?.copyWith(type: value, operation: null, value: '')));
    valueController.clear();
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

  // TV editing shares this controller with a separate keyboard route.
  // The visible draft must also be current when Back closes that route.
  void _readValue() {
    final value = valueController.text;
    if (value != state.filter?.value) {
      emit(state.copyWith(filter: state.filter?.copyWith(value: value)));
    }
  }

  bool isFilterValid() {
    final filter = state.filter;
    if (filter == null) return false;
    if (filter.filterAll) return filter.channelId != null;
    return filter.type != null &&
        filter.operation != null &&
        (filter.value?.isNotEmpty ?? false) &&
        filter.hasValidValue;
  }

  bool _saving = false;

  Future<bool> onSave() async {
    final filter = state.filter;
    if (_saving || isClosed || filter == null || !isFilterValid()) return false;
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

  bool get isNumberValue => state.filter?.type == FilterType.length;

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

  void toggleDay(int e) {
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

  void setStartTime(String newTime) {
    var comparison = newTime.compareTo(state.filter?.endTime ?? defaultEndTime);
    if (comparison < 0) {
      var filter = state.filter?.copyWith();
      filter?.startTime = newTime;
      emit(state.copyWith(filter: filter));
    }
  }

  void setEndTime(String newTime) {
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
