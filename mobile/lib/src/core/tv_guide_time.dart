import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'date_labels.dart';

class TvGuideTime {
  const TvGuideTime._(this.zoneId, this.label);

  static const _zones = {
    'RO': TvGuideTime._('Europe/Bucharest', 'Bucharest time'),
    'BG': TvGuideTime._('Europe/Sofia', 'Sofia time'),
    'GB': TvGuideTime._('Europe/London', 'London time'),
    'ES': TvGuideTime._('Europe/Madrid', 'Mainland Spain time'),
    'FR': TvGuideTime._('Europe/Paris', 'Paris time'),
    'CH': TvGuideTime._('Europe/Zurich', 'Zurich time'),
    'IT': TvGuideTime._('Europe/Rome', 'Rome time'),
    'DE': TvGuideTime._('Europe/Berlin', 'Berlin time'),
    'MD': TvGuideTime._('Europe/Chisinau', 'Chișinău time'),
    'US': TvGuideTime._('America/New_York', 'US Eastern time'),
  };
  static const utc = TvGuideTime._('UTC', 'UTC');

  factory TvGuideTime.forCountry(String country) => _zones[country] ?? utc;

  static final _locations = _loadLocations();
  static Map<String, tz.Location> _loadLocations() {
    tz_data.initializeTimeZones();
    return {
      for (final zone in _zones.values)
        zone.zoneId: tz.getLocation(zone.zoneId),
      utc.zoneId: tz.UTC,
    };
  }

  final String zoneId, label;
  tz.Location get _location => _locations[zoneId]!;

  tz.TZDateTime at(DateTime instant) => tz.TZDateTime.from(instant, _location);

  DateTime midnight(DateTime day, {int daysLater = 0}) =>
      tz.TZDateTime(_location, day.year, day.month, day.day + daysLater);

  String time(DateTime instant, {bool withZone = false}) {
    final zoned = at(instant);
    return withZone
        ? '${timeLabel(zoned)} ${zoned.timeZoneName}'
        : timeLabel(zoned);
  }

  String dateTime(DateTime instant) {
    final zoned = at(instant);
    return '${dateTimeLabel(zoned)} ${zoned.timeZoneName}';
  }

  String weekday(DateTime instant) => weekdayLabel(at(instant));
}
