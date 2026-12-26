import 'package:bloc/bloc.dart';

class TimePickerCubit extends Cubit<String> {
  TimePickerCubit(super.initialState);

  void addHours(int delta) => _adjust(0, delta, 24);

  void addMinutes(int delta) => _adjust(1, delta, 60);

  void _adjust(int index, int delta, int period) {
    final parts = state.split(':');
    final next = (int.parse(parts[index]) + delta) % period;
    parts[index] = next.toString().padLeft(2, '0');
    emit(parts.join(':'));
  }
}
