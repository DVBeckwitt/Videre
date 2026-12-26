import 'package:intl/intl.dart';

const _prefixes = ['', 'K', 'M', 'G', 'T', 'P', 'E', 'Z', 'Y'];
({String locale, NumberFormat format})? _lastDecimal;

/// Keep the active locale's formatter for successive download progress labels.
NumberFormat _decimal(String locale) {
  final last = _lastDecimal;
  if (last != null && last.locale == locale) return last.format;
  final format = NumberFormat.decimalPattern(locale);
  _lastDecimal = (locale: locale, format: format);
  return format;
}

/// Format bytes or a bitrate already expressed in bits. Decimal file sizes
/// use powers of 1000, binary cache limits use powers of 1024.
String prettyBytes(
  double number, {
  bool? signed,
  String? locale,
  bool? bits,
  bool? binary,
  int? minimumFractionDigits,
  int? maximumFractionDigits,
}) {
  final base = binary == true ? 1024 : 1000;
  final sign = switch (number) {
    < 0 => '-',
    _ when signed != true => '',
    0 => ' ',
    _ => '+',
  };
  var value = number.abs();
  var index = 0;
  while (value >= base && index < _prefixes.length - 1) {
    value /= base;
    index++;
  }

  final String label;
  if (minimumFractionDigits != null || maximumFractionDigits != null) {
    final format = NumberFormat.decimalPattern(locale ?? 'en');
    if (locale == null) format.turnOffGrouping();
    if (minimumFractionDigits != null) {
      format.minimumFractionDigits = minimumFractionDigits;
    }
    if (maximumFractionDigits != null) {
      format.maximumFractionDigits = maximumFractionDigits;
    }
    label = format.format(value);
  } else {
    if (value >= 1) value = double.parse(value.toStringAsPrecision(3));
    // Rounding 999.5 KB to three significant digits crosses a unit boundary.
    if (value >= base && index < _prefixes.length - 1) {
      value /= base;
      index++;
    }
    if (locale != null) {
      label = _decimal(locale).format(value);
    } else {
      final text = value.toString();
      label = text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
    }
  }

  final unit = index == 0
      ? (bits == true ? 'b' : 'B')
      : '${_prefixes[index]}${binary == true ? 'i' : ''}${bits == true ? 'bit' : 'B'}';
  return '$sign$label $unit';
}
