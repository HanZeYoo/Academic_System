import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:academic_system/models/ecr_transmutation_model.dart';
import 'package:academic_system/services/early_warning_service.dart';
import 'package:academic_system/services/grade_calculator_service.dart';

part 'database/database_auth.dart';
part 'database/database_students.dart';
part 'database/database_teachers.dart';
part 'database/database_grades.dart';
part 'database/database_attendance.dart';
part 'database/database_communications.dart';
part 'database/database_school_year.dart';

class _TimedCacheEntry<T> {
  final T value;
  final DateTime expiresAt;
  const _TimedCacheEntry(this.value, this.expiresAt);
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class DatabaseHelper {
  static final DatabaseHelper _instance = DatabaseHelper._internal();

  factory DatabaseHelper() => _instance;

  DatabaseHelper._internal();

  // ── Short-lived In-Memory TTL Caches ─────────────────────────────────────
  static const Duration _schoolYearCacheTtl = Duration(minutes: 5);
  static const Duration _entityCacheTtl = Duration(minutes: 2);

  _TimedCacheEntry<String>? _activeSchoolYearCache;
  _TimedCacheEntry<List<String>>? _allSchoolYearsCache;
  final Map<String, _TimedCacheEntry<Map<String, dynamic>?>> _studentEmailCache = {};
  final Map<String, _TimedCacheEntry<Map<String, dynamic>?>> _teacherEmailCache = {};
  final Map<String, _TimedCacheEntry<Map<String, dynamic>?>> _assessmentSetupCache = {};

  /// Clears all cached metadata and entity lookups (e.g., on logout or user switch).
  void clearCache() {
    _activeSchoolYearCache = null;
    _allSchoolYearsCache = null;
    _studentEmailCache.clear();
    _teacherEmailCache.clear();
    _assessmentSetupCache.clear();
    clearTransmutationCache();
  }

  void invalidateStudentCache([String? email]) {
    if (email != null) {
      _studentEmailCache.remove(email.trim().toLowerCase());
    } else {
      _studentEmailCache.clear();
    }
  }

  void invalidateTeacherCache([String? email]) {
    if (email != null) {
      _teacherEmailCache.remove(email.trim().toLowerCase());
    } else {
      _teacherEmailCache.clear();
    }
  }

  void invalidateAssessmentSetupCache() {
    _assessmentSetupCache.clear();
  }

  /// Returns the default password for a student account: their LRN / Student ID
  /// (trimmed), falling back to 'student123' only if the ID is unexpectedly empty.
  static String defaultStudentPassword(String? studentId) {
    final trimmed = studentId?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : 'student123';
  }

  /// Normalizes an RFID / NFC UID string to match the colon-separated uppercase hex
  /// format emitted by Android/iOS NFC scans (e.g. `04:A1:2B:3C`).
  /// Returns `null` when null or blank.
  static String? normalizeNfcUid(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;

    // Case 1: Separated hex bytes (e.g. "04:a1:2b:3c", "04-A1-2B-3C", "04 A1 2B 3C", "4:a1:2b:3c")
    if (RegExp(r'^[0-9a-fA-F]{1,2}(?:[:\-\s]+[0-9a-fA-F]{1,2})+$').hasMatch(trimmed)) {
      return trimmed
          .split(RegExp(r'[:\-\s]+'))
          .map((part) => part.padLeft(2, '0').toUpperCase())
          .join(':');
    }

    // Case 2: Continuous pure hex string for standard 4-, 7-, or 10-byte NFC UIDs (8, 14, or 20 chars)
    if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(trimmed) &&
        (trimmed.length == 8 || trimmed.length == 14 || trimmed.length == 20)) {
      final upper = trimmed.toUpperCase();
      final pairs = <String>[];
      for (int i = 0; i < upper.length; i += 2) {
        pairs.add(upper.substring(i, i + 2));
      }
      return pairs.join(':');
    }

    // Case 3: Other custom/decimal RFID formats — preserve trimmed uppercase value
    return trimmed.toUpperCase();
  }

  String _hashPassword(String password) {
    final bytes = utf8.encode(password);
    return sha256.convert(bytes).toString();
  }

  /// Invokes the privileged `admin-manage-user` Edge Function (requires authenticated
  /// teacher/admin JWT verified server-side).
  Future<void> _invokeAdminManageUser(Map<String, dynamic> body) async {
    final res = await Supabase.instance.client.functions
        .invoke('admin-manage-user', body: body)
        .timeout(const Duration(seconds: 20));

    if (res.status != 200 || (res.data is Map && res.data['error'] != null)) {
      final errMsg = (res.data is Map ? res.data['error'] : res.data)?.toString() ??
          'Request failed (${res.status}).';
      throw Exception(errMsg);
    }
  }


  /// (e.g., '1st Term' <-> '1st Quarter', '2nd Term' <-> '2nd Quarter')
  static List<String> getPeriodAliases(String period) {
    final lower = period.toLowerCase().trim();
    if (lower.contains('1st') || lower.contains('first') || lower.contains('q1')) {
      return ['1st Term', '1st Quarter'];
    } else if (lower.contains('2nd') || lower.contains('second') || lower.contains('q2')) {
      return ['2nd Term', '2nd Quarter'];
    } else if (lower.contains('3rd') || lower.contains('third') || lower.contains('q3')) {
      return ['3rd Term', '3rd Quarter'];
    } else if (lower.contains('4th') || lower.contains('fourth') || lower.contains('q4')) {
      return ['4th Term', '4th Quarter'];
    }
    return [period];
  }

  /// Returns all equivalent naming aliases for an assessment category.
  static List<String> getCategoryAliases(String category) {
    final catLower = category.toLowerCase().trim();
    if (catLower.contains('written') || catLower == 'ww' || catLower == 'quiz' || catLower == 'seatwork') {
      return ['Written Works', 'Written Work', 'Written Tasks', 'Written Task', 'WW', 'Quiz', 'Seatwork'];
    }
    if (catLower.contains('performance') || catLower == 'pt' || catLower.contains('task')) {
      return ['Performance Tasks', 'Performance Task', 'PT', 'Performance', 'Gawaing Pagganap'];
    }
    if (catLower.contains('exam') || catLower.contains('test') || catLower.contains('quarterly') || catLower == 'qa') {
      return ['Term Exams', 'Term Exam', 'Quarterly Assessment', 'QA', 'Quarterly Exam', 'Tests', 'Summative Test'];
    }
    return [category];
  }

  /// Returns all equivalent naming aliases for an item label within a category.
  static List<String> getItemAliases(String category, String itemLabel) {
    final Set<String> aliases = {itemLabel.trim()};
    final numMatch = RegExp(r'\d+').firstMatch(itemLabel);
    final catLower = category.toLowerCase().trim();
    if (numMatch != null) {
      final num = numMatch.group(0)!;
      if (catLower.contains('written') || catLower == 'ww' || catLower == 'quiz') {
        aliases.addAll([
          'Written Works $num',
          'Written Work $num',
          'Written Tasks $num',
          'Written Task $num',
          'WW$num',
          'WW $num',
          'Quiz $num',
        ]);
      } else if (catLower.contains('performance') || catLower == 'pt') {
        aliases.addAll([
          'Performance Tasks $num',
          'Performance Task $num',
          'PT$num',
          'PT $num',
        ]);
      } else if (catLower.contains('exam') || catLower.contains('test') || catLower.contains('quarterly') || catLower == 'qa') {
        aliases.addAll([
          'Term Exams $num',
          'Term Exam $num',
          'QA$num',
          'QA $num',
          'Quarterly Assessment $num',
          'Quarterly Exam $num',
          'Quarterly Exam',
          'Quarterly Assessment',
          'Summative Test$num',
          'Summative Test $num',
        ]);
      }
    } else {
      if (catLower.contains('written') || catLower == 'ww' || catLower == 'quiz') {
        aliases.addAll([
          'Written Works 1',
          'Written Work 1',
          'WW1',
          'WW 1',
          'Quiz 1',
          'Written Works',
          'Written Work',
        ]);
      } else if (catLower.contains('performance') || catLower == 'pt') {
        aliases.addAll([
          'Performance Tasks 1',
          'Performance Task 1',
          'PT1',
          'PT 1',
          'Performance Tasks',
          'Performance Task',
        ]);
      } else if (catLower.contains('exam') || catLower.contains('test') || catLower.contains('quarterly') || catLower == 'qa') {
        aliases.addAll([
          'Term Exams 1',
          'Term Exam 1',
          'QA1',
          'QA 1',
          'Quarterly Assessment 1',
          'Quarterly Exam 1',
          'Quarterly Exam',
          'Quarterly Assessment',
          'Term Exam',
          'Term Exams',
          'QA',
        ]);
      }
    }
    return aliases.toList();
  }


  String _assessmentSetupCacheKey({
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String gradingPeriod,
  }) {
    final pLower = gradingPeriod.toLowerCase().trim();
    final pNorm = pLower.contains('1st') || pLower.contains('q1')
        ? 'q1'
        : (pLower.contains('2nd') || pLower.contains('q2')
            ? 'q2'
            : (pLower.contains('3rd') || pLower.contains('q3')
                ? 'q3'
                : (pLower.contains('4th') || pLower.contains('q4')
                    ? 'q4'
                    : pLower)));
    return '${subjectCode.trim().toLowerCase()}|${sectionName.trim().toLowerCase()}|${gradeLevel.trim().toLowerCase()}|$pNorm';
  }


  static const int announcementAutoArchiveDays = 30;

  /// Returns true if an active, unpinned announcement is at least [archiveAfterDays]
  /// days old based on its `date_posted` (YYYY-MM-DD) and should be auto-archived.
  static bool shouldAutoArchiveAnnouncement(
    Map<String, dynamic> announcement, {
    DateTime? now,
    int archiveAfterDays = announcementAutoArchiveDays,
  }) {
    final isPinned = announcement['is_pinned'] == 1 || announcement['is_pinned'] == true;
    if (isPinned) return false;

    final status = (announcement['status'] ?? 'Active').toString().trim().toLowerCase();
    if (status == 'archived') return false;

    final rawDate = announcement['date_posted']?.toString().trim();
    if (rawDate == null || rawDate.isEmpty) return false;
    final parsed = DateTime.tryParse(rawDate);
    if (parsed == null) return false;

    final reference = now ?? DateTime.now();
    final today = DateTime(reference.year, reference.month, reference.day);
    final postedDay = DateTime(parsed.year, parsed.month, parsed.day);
    return today.difference(postedDay).inDays >= archiveAfterDays;
  }

  /// Returns true if the announcement is already archived or has passed the auto-archive threshold.
  static bool isAnnouncementArchived(
    Map<String, dynamic> announcement, {
    DateTime? now,
    int archiveAfterDays = announcementAutoArchiveDays,
  }) {
    final status = (announcement['status'] ?? 'Active').toString().trim().toLowerCase();
    if (status == 'archived') return true;
    return shouldAutoArchiveAnnouncement(
      announcement,
      now: now,
      archiveAfterDays: archiveAfterDays,
    );
  }


  static const Map<String, String> _jhsNextGrade = {
    'Grade 7': 'Grade 8',
    'Grade 8': 'Grade 9',
    'Grade 9': 'Grade 10',
    'Grade 10': 'Grade 10', // Will be Graduated
  };



  static EcrTransmutationTable? _activeTransmutationTable;
  static final Map<String, EcrTransmutationTable> _transmutationCache = {};
  static final Map<String, DateTime> _missingTransmutationKeys = {};

  SupabaseClient? _tryGetSupabaseClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Clears in-memory transmutation caches (e.g., on logout or in tests).
  static void clearTransmutationCache() {
    _transmutationCache.clear();
    _missingTransmutationKeys.clear();
    _activeTransmutationTable = null;
  }

  static String _normalizeTransKey(String subjectCode, [String? section]) {
    final s = subjectCode.trim().toLowerCase();
    if (section != null && section.trim().isNotEmpty) {
      final sec = section.trim().toLowerCase();
      return '${s}_$sec';
    }
    return s;
  }

  /// Set the active transmutation table in-memory for the current session
  static void setActiveTransmutationTable(EcrTransmutationTable? table) {
    _activeTransmutationTable = table;
  }

  /// Get the currently active transmutation table
  static EcrTransmutationTable? get activeTransmutationTable => _activeTransmutationTable;


  static String buildScoreCompositeKey({
    required String studentId,
    required String subjectCode,
    required String category,
    required String itemLabel,
    required String gradingPeriod,
    String? schoolYear,
  }) {
    final cleanId = studentId.replaceAll(RegExp(r'[\s\-]'), '').toLowerCase();
    final cleanLabel = itemLabel.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    final lowerPeriod = gradingPeriod.toLowerCase();
    final periodNorm = lowerPeriod.contains('1st') || lowerPeriod.contains('q1')
        ? 'q1'
        : (lowerPeriod.contains('2nd') || lowerPeriod.contains('q2')
            ? 'q2'
            : (lowerPeriod.contains('3rd') || lowerPeriod.contains('q3')
                ? 'q3'
                : (lowerPeriod.contains('4th') || lowerPeriod.contains('q4')
                    ? 'q4'
                    : lowerPeriod)));
    final yearNorm = (schoolYear ?? '').trim().toLowerCase();
    return '$cleanId|${subjectCode.toLowerCase()}|${category.toLowerCase()}|$cleanLabel|$periodNorm|$yearNorm';
  }


}
