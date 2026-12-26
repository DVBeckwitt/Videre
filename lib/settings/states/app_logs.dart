import 'package:bloc/bloc.dart';
import 'package:flutter/services.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../globals.dart';
import '../models/db/app_logs.dart';

part 'app_logs.freezed.dart';

class AppLogsCubit extends Cubit<AppLogsState> {
  AppLogsCubit(super.initialState);

  void selectLog(String id, bool? add) {
    if (state.selected.contains(id) == (add ?? false)) return;
    final selected = List<String>.from(state.selected);
    if (add ?? false) {
      selected.add(id);
    } else {
      selected.remove(id);
    }
    emit(state.copyWith(selected: selected));
  }

  void copySelectedLogsToClipboard() {
    final selected = state.selected.toSet();
    final toClipboard = state.logs.reversed
        .where((element) => selected.contains(element.uuid))
        .map((e) =>
            '[${e.level}] [${e.logger}] - ${e.time} - ${e.message} ${e.stacktrace != null ? '\n${e.stacktrace}' : ''}')
        .join("\n");

    Clipboard.setData(ClipboardData(text: toClipboard));

    emit(state.copyWith(selected: []));
  }

  void selectAll() {
    if (state.selected.isEmpty) {
      emit(state.copyWith(selected: state.logs.map((e) => e.uuid).toList()));
    } else {
      emit(state.copyWith(selected: []));
    }
  }
}

@freezed
sealed class AppLogsState with _$AppLogsState {
  const factory AppLogsState(
      {@Default([]) List<AppLog> logs,
      @Default([]) List<String> selected}) = _AppLogsState;

  static AppLogsState init() {
    return AppLogsState(logs: db.getAppLogs().reversed.toList());
  }
}
