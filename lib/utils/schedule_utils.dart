/// Utilities for filtering class schedules by weekday and checking ongoing sessions.
class ScheduleUtils {
  static const List<String> _weekdayNames = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  /// Converts Dart's `DateTime.weekday` (1 = Monday .. 7 = Sunday) to full day name.
  static String weekdayName(int weekday) {
    if (weekday < 1 || weekday > 7) return '';
    return _weekdayNames[weekday - 1];
  }

  /// Checks whether [scheduleText] includes the given [weekday] (1 = Mon .. 7 = Sun).
  static bool isScheduledForWeekday(String? scheduleText, int weekday) {
    if (scheduleText == null) return false;
    final raw = scheduleText.trim().toLowerCase();
    if (raw.isEmpty || raw == 'tba') return false;

    if (raw.contains('daily') || raw.contains('everyday')) {
      return true;
    }

    // Handle common Monday–Friday ranges.
    final normalizedRange = raw.replaceAll('–', '-').replaceAll(RegExp(r'\s+'), ' ');
    if (normalizedRange == 'mon-fri' ||
        normalizedRange == 'mon - fri' ||
        normalizedRange == 'monday-friday' ||
        normalizedRange == 'monday - friday' ||
        normalizedRange == 'm-f' ||
        normalizedRange == 'm - f') {
      return weekday >= 1 && weekday <= 5;
    }

    final days = <int>{};
    final tokens = raw
        .split(RegExp(r'[,/;&\s]+'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty);

    for (final token in tokens) {
      final single = _parseNamedDay(token);
      if (single != null) {
        days.add(single);
        continue;
      }

      // Handle compact schedules like "mwf", "tth", "mtwthf", "mtwhf".
      if (RegExp(r'^[mtwhfsu]+$').hasMatch(token)) {
        _parseCompactDays(token, days);
      }
    }

    return days.contains(weekday);
  }

  static int? _parseNamedDay(String token) {
    switch (token) {
      case 'mon':
      case 'monday':
      case 'mo':
        return DateTime.monday;
      case 'tue':
      case 'tues':
      case 'tuesday':
      case 'tu':
        return DateTime.tuesday;
      case 'wed':
      case 'wednesday':
      case 'we':
        return DateTime.wednesday;
      case 'thu':
      case 'thur':
      case 'thurs':
      case 'thursday':
      case 'th':
        return DateTime.thursday;
      case 'fri':
      case 'friday':
      case 'fr':
        return DateTime.friday;
      case 'sat':
      case 'saturday':
      case 'sa':
        return DateTime.saturday;
      case 'sun':
      case 'sunday':
      case 'su':
        return DateTime.sunday;
      default:
        return null;
    }
  }

  static void _parseCompactDays(String token, Set<int> out) {
    int i = 0;
    while (i < token.length) {
      if (i + 1 < token.length) {
        final pair = token.substring(i, i + 2);
        if (pair == 'th') {
          out.add(DateTime.thursday);
          i += 2;
          continue;
        }
        if (pair == 'sa') {
          out.add(DateTime.saturday);
          i += 2;
          continue;
        }
        if (pair == 'su') {
          out.add(DateTime.sunday);
          i += 2;
          continue;
        }
      }

      switch (token[i]) {
        case 'm':
          out.add(DateTime.monday);
          break;
        case 't':
          out.add(DateTime.tuesday);
          break;
        case 'w':
          out.add(DateTime.wednesday);
          break;
        case 'h':
          out.add(DateTime.thursday);
          break;
        case 'f':
          out.add(DateTime.friday);
          break;
        case 's':
          out.add(DateTime.saturday);
          break;
        case 'u':
          out.add(DateTime.sunday);
          break;
      }
      i++;
    }
  }

  /// Checks whether [now] falls within [timeText] (e.g. "8:00 AM - 9:00 AM" or "13:00 - 14:30").
  static bool isTimeRangeOngoing(String? timeText, DateTime now) {
    if (timeText == null) return false;
    final raw = timeText.trim();
    if (raw.isEmpty || raw.toLowerCase() == 'tba') return false;

    final parts = raw.split(RegExp(r'\s*(?:-|–|\bto\b)\s*', caseSensitive: false));
    if (parts.length != 2) return false;

    final startMin = _parseMinutesSinceMidnight(parts[0]);
    final endMin = _parseMinutesSinceMidnight(parts[1]);
    if (startMin == null || endMin == null || endMin <= startMin) return false;

    final nowMin = now.hour * 60 + now.minute;
    return nowMin >= startMin && nowMin < endMin;
  }

  static int? _parseMinutesSinceMidnight(String input) {
    final cleaned = input.trim().toUpperCase();
    final match = RegExp(r'^(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?$').firstMatch(cleaned);
    if (match == null) return null;

    var hour = int.tryParse(match.group(1) ?? '');
    final minute = int.tryParse(match.group(2) ?? '0');
    final period = match.group(3);

    if (hour == null || minute == null || minute < 0 || minute >= 60) return null;

    if (period != null) {
      if (hour < 1 || hour > 12) return null;
      if (period == 'AM') {
        if (hour == 12) hour = 0;
      } else if (period == 'PM') {
        if (hour != 12) hour += 12;
      }
    } else {
      if (hour < 0 || hour > 23) return null;
    }

    return hour * 60 + minute;
  }
}
