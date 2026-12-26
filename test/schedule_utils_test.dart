import 'package:academic_system/utils/schedule_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ScheduleUtils.isScheduledForWeekday', () {
    test('handles comma-separated day names', () {
      expect(ScheduleUtils.isScheduledForWeekday('Mon, Wed, Fri', DateTime.monday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('Mon, Wed, Fri', DateTime.tuesday), isFalse);
      expect(ScheduleUtils.isScheduledForWeekday('Mon, Wed, Fri', DateTime.wednesday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('Mon, Wed, Fri', DateTime.friday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('Mon, Wed, Fri', DateTime.sunday), isFalse);
    });

    test('handles Mon-Fri and Daily', () {
      expect(ScheduleUtils.isScheduledForWeekday('Mon-Fri', DateTime.thursday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('Mon-Fri', DateTime.saturday), isFalse);
      expect(ScheduleUtils.isScheduledForWeekday('Daily', DateTime.sunday), isTrue);
    });

    test('distinguishes Tue and Thu in compact TTh and MWF formats', () {
      expect(ScheduleUtils.isScheduledForWeekday('TTh', DateTime.tuesday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('TTh', DateTime.thursday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('TTh', DateTime.monday), isFalse);
      expect(ScheduleUtils.isScheduledForWeekday('MWF', DateTime.wednesday), isTrue);
      expect(ScheduleUtils.isScheduledForWeekday('MWF', DateTime.thursday), isFalse);
    });

    test('returns false for empty or TBA', () {
      expect(ScheduleUtils.isScheduledForWeekday('', DateTime.monday), isFalse);
      expect(ScheduleUtils.isScheduledForWeekday('TBA', DateTime.monday), isFalse);
      expect(ScheduleUtils.isScheduledForWeekday(null, DateTime.monday), isFalse);
    });
  });

  group('ScheduleUtils.isTimeRangeOngoing', () {
    test('matches 12-hour AM/PM ranges correctly', () {
      expect(
        ScheduleUtils.isTimeRangeOngoing('8:00 AM - 9:00 AM', DateTime(2026, 12, 28, 8, 30)),
        isTrue,
      );
      expect(
        ScheduleUtils.isTimeRangeOngoing('8:00 AM - 9:00 AM', DateTime(2026, 12, 28, 9, 0)),
        isFalse,
      );
      expect(
        ScheduleUtils.isTimeRangeOngoing('12:00 PM - 1:30 PM', DateTime(2026, 12, 28, 12, 45)),
        isTrue,
      );
    });

    test('matches 24-hour ranges correctly', () {
      expect(
        ScheduleUtils.isTimeRangeOngoing('13:00 - 14:30', DateTime(2026, 12, 28, 14, 0)),
        isTrue,
      );
      expect(
        ScheduleUtils.isTimeRangeOngoing('13:00 - 14:30', DateTime(2026, 12, 28, 12, 59)),
        isFalse,
      );
    });

    test('returns false for TBA or malformed time ranges', () {
      expect(ScheduleUtils.isTimeRangeOngoing('TBA', DateTime(2026, 12, 28, 9, 0)), isFalse);
      expect(ScheduleUtils.isTimeRangeOngoing('9:00 AM', DateTime(2026, 12, 28, 9, 0)), isFalse);
    });
  });
}
