import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/date_labels.dart';
import 'package:nex/src/widgets/release_details.dart';

void main() {
  test('release labels use calendar dates including leap day', () {
    expect(calendarDateLabel('2026-05-03'), '3 May 2026');
    expect(calendarDateLabel('2026-03-05'), '5 March 2026');
    expect(calendarDateLabel('2028-02-29'), '29 February 2028');
    expect(calendarDateLabel('2028-02-29', shortMonth: true), '29 Feb 2028');
    expect(calendarDateLabel('2027-02-29'), isNull);
    expect(calendarDateLabel('2026-05-03T00:00:00Z'), isNull);
    expect(displayReleaseDate(null), 'Date not listed yet');
  });

  test('broadcast labels use the local day of an instant', () {
    final east = DateTime.parse('2026-05-03T00:15:00+03:00');
    final west = DateTime.parse('2026-05-02T17:15:00-04:00');
    expect(east, west);
    final local = east.toLocal();
    final day = local.day;
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    expect(localDateLabel(east), '$day May 2026');
    expect(localDateTimeLabel(east), '$day May, $hour:$minute');
    expect(localDateTimeLabel(west), localDateTimeLabel(east));
    expect(calendarDateLabel('2026-05-03'), '3 May 2026');
  });
}
