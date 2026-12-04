import 'package:intl/intl.dart';

final _dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _date = DateFormat('d MMMM y', 'en_US');
final _shortDate = DateFormat('d MMM y', 'en_US');
final _dayTime = DateFormat('d MMMM, HH:mm', 'en_US');
final _weekday = DateFormat('EEE d MMM', 'en_US');
final _time = DateFormat('HH:mm', 'en_US');

/// Calendar dates are independent of the device's time zone.
String? calendarDateLabel(String? value, {bool shortMonth = false}) {
  if (value == null || !_dateOnly.hasMatch(value)) return null;
  final date = DateTime.tryParse('${value}T00:00:00Z');
  if (date == null || !date.toIso8601String().startsWith('${value}T')) {
    return null;
  }
  return (shortMonth ? _shortDate : _date).format(date);
}

/// Broadcast and notification timestamps are displayed in viewer local time.
String localDateLabel(DateTime instant) => _date.format(instant.toLocal());
String localDateTimeLabel(DateTime instant) =>
    _dayTime.format(instant.toLocal());
String localWeekdayLabel(DateTime instant) =>
    _weekday.format(instant.toLocal());
String localTimeLabel(DateTime instant) => _time.format(instant.toLocal());
