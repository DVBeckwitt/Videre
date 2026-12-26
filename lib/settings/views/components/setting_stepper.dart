import 'package:flutter/material.dart';

Widget settingStepper(num value, int minimum, int maximum,
    Future<void> Function({required bool increase})? adjust) {
  return Row(mainAxisSize: MainAxisSize.min, children: [
    IconButton(
        onPressed: adjust != null && value > minimum
            ? () => adjust(increase: false)
            : null,
        icon: const Icon(Icons.remove)),
    Text(value.floor().toString()),
    IconButton(
        onPressed: adjust != null && value < maximum
            ? () => adjust(increase: true)
            : null,
        icon: const Icon(Icons.add)),
  ]);
}
