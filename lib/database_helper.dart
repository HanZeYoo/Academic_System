import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:academic_system/models/ecr_transmutation_model.dart';
import 'package:academic_system/services/early_warning_service.dart';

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

  /// Sends a password reset email via Supabase Auth.
  Future<void> sendPasswordResetEmail(String email) async {
    await Supabase.instance.client.auth.resetPasswordForEmail(email.trim());
  }

  // Add a student
  Future<void> addStudent({
    required String studentId,
    required String name,
    required String gradeLevel,
    required String section,
    required String email,
    required String parentEmail,
    String? gender,
    String? birthdate,
    String? contactNumber,
    String? parentName,
    String? parentContact,
    String? address,
  }) async {
    final activeYear = await getActiveSchoolYear();
    final trimmedStudentId = studentId.trim();
    final studentDefaultPassword = defaultStudentPassword(trimmedStudentId);

    // Insert student
    await Supabase.instance.client.from('students').insert({
      'student_id': trimmedStudentId,
      'name': name,
      'grade_level': gradeLevel,
      'section': section,
      'email': email,
      'parent_email': parentEmail,
      'gender': gender,
      'birthdate': birthdate,
      'contact_number': contactNumber,
      'parent_name': parentName,
      'parent_contact': parentContact,
      'address': address,
      'school_year': activeYear,
    });

    // Auto-create user account for student (without replacing active Admin session)
    if (email.trim().isNotEmpty) {
      try {
        await _invokeAdminManageUser({
          'action': 'create_user',
          'email': email.trim(),
          'password': studentDefaultPassword,
          'role': 'student',
          'mustChangePassword': true,
          'conflictOnExisting': false,
        });
      } catch (e) {
        print('Error creating student account: $e');
      }
    }
    // Auto-create user account for parent (without replacing active Admin session)
    if (parentEmail.trim().isNotEmpty) {
      try {
        await _invokeAdminManageUser({
          'action': 'create_user',
          'email': parentEmail.trim(),
          'password': 'parent123',
          'role': 'parent',
          'mustChangePassword': true,
          'conflictOnExisting': false,
        });
      } catch (e) {
        print('Error creating parent account: $e');
      }
    }
  }

  // Get students by parent email
  Future<List<Map<String, dynamic>>> getStudentsByParentEmail(String parentEmail) async {
    final results = await Supabase.instance.client.from('students').select().eq('parent_email', parentEmail);
    return List<Map<String, dynamic>>.from(results);
  }

  // Update a student
  Future<void> updateStudent(
    int id, {
    String? oldEmail,
    String? studentId,
    String? name,
    String? gradeLevel,
    String? section,
    String? email,
    String? parentEmail,
    String? gender,
    String? birthdate,
    String? contactNumber,
    String? parentName,
    String? parentContact,
    String? address,
  }) async {
    await Supabase.instance.client.from('students').update({
      if (studentId != null) 'student_id': studentId,
      if (name != null) 'name': name,
      if (gradeLevel != null) 'grade_level': gradeLevel,
      if (section != null) 'section': section,
      if (email != null) 'email': email,
      if (parentEmail != null) 'parent_email': parentEmail,
      if (gender != null) 'gender': gender,
      if (birthdate != null) 'birthdate': birthdate,
      if (contactNumber != null) 'contact_number': contactNumber,
      if (parentName != null) 'parent_name': parentName,
      if (parentContact != null) 'parent_contact': parentContact,
      if (address != null) 'address': address,
    }).eq('id', id);

    if (oldEmail != null && email != null && oldEmail != email) {
      try {
        await Supabase.instance.client.rpc('update_user_email', params: {
          'old_email': oldEmail,
          'new_email': email,
        });
      } catch (e) {
        print('Error updating user email via RPC (Student): $e');
      }
    }
    invalidateStudentCache(oldEmail);
    invalidateStudentCache(email);
  }

  // Complete student profile on first login
  Future<void> completeStudentProfile(
    String studentEmail, {
    required String name,
    required String gender,
    required String birthdate,
    required String contactNumber,
    required String address,
  }) async {
    // 1. Update the student record (guardian info is managed by Admin/Registrar)
    await Supabase.instance.client.from('students').update({
      'name': name,
      'gender': gender,
      'birthdate': birthdate,
      'contact_number': contactNumber,
      'address': address,
    }).eq('email', studentEmail);
    invalidateStudentCache(studentEmail);
  }

  // Generate parent account manually
  Future<void> generateParentAccount(String parentEmail, String parentName, String studentName) async {
    final cleanEmail = parentEmail.trim();
    if (cleanEmail.isEmpty) return;

    await _invokeAdminManageUser({
      'action': 'create_user',
      'email': cleanEmail,
      'password': 'parent123',
      'role': 'parent',
      'mustChangePassword': true,
      'conflictOnExisting': true,
    });
  }

  // Get all users (for user management)
  Future<List<Map<String, dynamic>>> getAllUsers() async {
    final results = await Supabase.instance.client
        .from('users')
        .select('id, username, role')
        .order('role', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Create a new admin or staff account
  Future<void> createAdminAccount(String email, String password, {String role = 'admin'}) async {
    await _invokeAdminManageUser({
      'action': 'create_user',
      'email': email.trim(),
      'password': password,
      'role': role,
      'mustChangePassword': true,
      'conflictOnExisting': true,
    });
    await logAuditEvent(
      action: 'USER_CREATED',
      targetType: 'users',
      targetId: email.trim(),
      details: 'Created $role account',
    );
  }

  // Delete a user account from both Supabase Auth and public.users
  Future<void> deleteUser(String username) async {
    await _invokeAdminManageUser({
      'action': 'delete_user',
      'email': username.trim(),
    });
    await logAuditEvent(
      action: 'USER_DELETED',
      targetType: 'users',
      targetId: username.trim(),
      details: 'Deleted user account from Auth and database',
    );
  }

  // ── Grading Deadlines ─────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getGradingDeadlines() async {
    final activeYear = await getActiveSchoolYear();
    try {
      final results = await Supabase.instance.client
          .from('grading_deadlines')
          .select()
          .eq('school_year', activeYear)
          .order('id', ascending: true);
      return List<Map<String, dynamic>>.from(results);
    } catch (e) {
      print('Error getting grading deadlines: $e');
      return [];
    }
  }

  Future<void> saveGradingDeadline({
    required String quarter,
    required String startDate,
    required String endDate,
    String? extendedUntil,
  }) async {
    final activeYear = await getActiveSchoolYear();
    final aliases = getPeriodAliases(quarter);
    final existing = await Supabase.instance.client
        .from('grading_deadlines')
        .select()
        .inFilter('quarter', aliases)
        .eq('school_year', activeYear)
        .limit(1)
        .maybeSingle();

    final data = {
      'quarter': quarter,
      'start_date': startDate,
      'end_date': endDate,
      'school_year': activeYear,
      'is_extended': extendedUntil != null,
      'extended_until': extendedUntil,
    };

    if (existing != null) {
      await Supabase.instance.client
          .from('grading_deadlines')
          .update(data)
          .eq('id', existing['id']);
    } else {
      await Supabase.instance.client
          .from('grading_deadlines')
          .insert(data);
    }
    await logAuditEvent(
      action: 'DEADLINE_UPDATED',
      targetType: 'grading_deadlines',
      targetId: '$quarter ($activeYear)',
      details: extendedUntil != null
          ? 'Window: $startDate to $endDate (extended until $extendedUntil)'
          : 'Window: $startDate to $endDate',
    );
  }

  /// Returns true if encoding is currently allowed for the given quarter.
  /// Encoding is allowed if today is between start_date and end_date (inclusive),
  /// or if an extension is active and today <= extended_until.
  Future<bool> isEncodingAllowed(String quarter) async {
    final activeYear = await getActiveSchoolYear();
    final aliases = getPeriodAliases(quarter);
    try {
      final result = await Supabase.instance.client
          .from('grading_deadlines')
          .select()
          .inFilter('quarter', aliases)
          .eq('school_year', activeYear)
          .limit(1)
          .maybeSingle();

      if (result == null) return true; // No deadline set = allow by default

      final today = DateTime.now();
      final start = DateTime.tryParse(result['start_date'] ?? '');
      final end = DateTime.tryParse(result['end_date'] ?? '');
      final extendedUntil = result['is_extended'] == true
          ? DateTime.tryParse(result['extended_until'] ?? '')
          : null;

      if (start == null || end == null) return true;

      // Normalize to date only (no time component)
      final todayDate = DateTime(today.year, today.month, today.day);
      final startDate = DateTime(start.year, start.month, start.day);
      final endDate = DateTime(end.year, end.month, end.day);

      // Check if within normal range
      if (todayDate.isAfter(startDate.subtract(const Duration(days: 1))) &&
          todayDate.isBefore(endDate.add(const Duration(days: 1)))) {
        return true;
      }

      // Check if within extension
      if (extendedUntil != null) {
        final extDate = DateTime(extendedUntil.year, extendedUntil.month, extendedUntil.day);
        if (todayDate.isBefore(extDate.add(const Duration(days: 1)))) {
          return true;
        }
      }

      return false;
    } catch (e) {
      print('Error checking encoding allowed: $e');
      return true; // Fail open — allow encoding if DB error
    }
  }

  // Get all active students

  Future<List<Map<String, dynamic>>> getStudents() async {
    final results = await Supabase.instance.client.from('students').select().eq('is_active', 1).order('id', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get archived students
  Future<List<Map<String, dynamic>>> getArchivedStudents() async {
    final results = await Supabase.instance.client.from('students').select().eq('is_active', 0).order('id', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Soft delete a student (with retention timestamp)
  Future<void> softDeleteStudent(int id, {String? studentId}) async {
    final updateData = {
      'is_active': 0,
      'deleted_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      if (id > 0) {
        await Supabase.instance.client.from('students').update(updateData).eq('id', id);
      } else if (studentId != null && studentId.isNotEmpty) {
        await Supabase.instance.client.from('students').update(updateData).eq('student_id', studentId);
      }
    } catch (e) {
      // Fallback if deleted_at column does not exist yet in Supabase schema
      if (id > 0) {
        await Supabase.instance.client.from('students').update({'is_active': 0}).eq('id', id);
      } else if (studentId != null && studentId.isNotEmpty) {
        await Supabase.instance.client.from('students').update({'is_active': 0}).eq('student_id', studentId);
      }
    }
  }

  // Restore a student
  Future<void> restoreStudent(int id, {String? studentId}) async {
    final updateData = {
      'is_active': 1,
      'deleted_at': null,
    };
    try {
      if (id > 0) {
        await Supabase.instance.client.from('students').update(updateData).eq('id', id);
      } else if (studentId != null && studentId.isNotEmpty) {
        await Supabase.instance.client.from('students').update(updateData).eq('student_id', studentId);
      }
    } catch (e) {
      // Fallback if deleted_at column does not exist yet in Supabase schema
      if (id > 0) {
        await Supabase.instance.client.from('students').update({'is_active': 1}).eq('id', id);
      } else if (studentId != null && studentId.isNotEmpty) {
        await Supabase.instance.client.from('students').update({'is_active': 1}).eq('student_id', studentId);
      }
    }
  }

  // Permanently delete a student from the database
  Future<void> permanentlyDeleteStudent(int id) async {
    await Supabase.instance.client.from('students').delete().eq('id', id);
    await logAuditEvent(
      action: 'RECORD_DELETED',
      targetType: 'students',
      targetId: 'id:$id',
      details: 'Permanently deleted student record',
    );
  }

  // Get a single student by email (with short-lived TTL cache)
  Future<Map<String, dynamic>?> getStudentByEmail(String email, {bool forceRefresh = false}) async {
    final key = email.trim().toLowerCase();
    if (!forceRefresh && key.isNotEmpty) {
      final cached = _studentEmailCache[key];
      if (cached != null && !cached.isExpired) {
        return cached.value != null ? Map<String, dynamic>.from(cached.value!) : null;
      }
    }

    final results = await Supabase.instance.client.from('students').select().eq('email', email).limit(1);
    if (results.isNotEmpty) {
      final map = Map<String, dynamic>.from(results.first);
      if (map['profile_picture'] == null || map['profile_picture'].toString().trim().isEmpty) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final cached = prefs.getString('profile_pic_student_$email');
          if (cached != null && cached.isNotEmpty) {
            map['profile_picture'] = cached;
          }
        } catch (_) {}
      }
      if (key.isNotEmpty) {
        _studentEmailCache[key] = _TimedCacheEntry(
          Map<String, dynamic>.from(map),
          DateTime.now().add(_entityCacheTtl),
        );
      }
      return map;
    }
    if (key.isNotEmpty) {
      _studentEmailCache[key] = _TimedCacheEntry(null, DateTime.now().add(_entityCacheTtl));
    }
    return null;
  }

  // Get a single student by student_id (dash-insensitive for NEU format)
  Future<Map<String, dynamic>?> getStudentByStudentId(String studentId) async {
    final raw = studentId.trim();
    if (raw.isEmpty) return null;

    // 1. Direct query
    final results = await Supabase.instance.client.from('students').select().eq('student_id', raw).limit(1);
    if (results.isNotEmpty) return results.first as Map<String, dynamic>;

    // 2. Dash-insensitive alternate query for NEU 9-digit IDs
    final clean = raw.replaceAll(RegExp(r'[\s\-]'), '');
    String? alternate;
    if (clean.length == 9 && RegExp(r'^\d{9}$').hasMatch(clean)) {
      if (raw.contains('-')) {
        alternate = clean; // raw has dashes -> try continuous 9 digits
      } else {
        alternate = '${clean.substring(0, 2)}-${clean.substring(2, 6)}-${clean.substring(6)}'; // raw is continuous 9 digits -> try ##-####-###
      }
    }

    if (alternate != null && alternate != raw) {
      final altResults = await Supabase.instance.client.from('students').select().eq('student_id', alternate).limit(1);
      if (altResults.isNotEmpty) return altResults.first as Map<String, dynamic>;
    }

    return null;
  }

  // Update student profile picture path
  Future<void> updateStudentProfilePicture(String email, String imagePath) async {
    try {
      await Supabase.instance.client.from('students').update({'profile_picture': imagePath}).eq('email', email);
    } catch (e) {
      print('Supabase updateStudentProfilePicture error: $e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (imagePath.isEmpty) {
        await prefs.remove('profile_pic_student_$email');
      } else {
        await prefs.setString('profile_pic_student_$email', imagePath);
      }
    } catch (_) {}
    invalidateStudentCache(email);
  }

  // Get student schedule based on enrolled grade level and section
  Future<List<Map<String, dynamic>>> getStudentSchedule(String email) async {
    final s = await getStudentByEmail(email);
    if (s != null) {
      final results = await Supabase.instance.client.from('subjects_classes')
          .select()
          .eq('grade_level', s['grade_level'])
          .eq('section_name', s['section']);
      return List<Map<String, dynamic>>.from(results);
    }
    return [];
  }

  // Get students by grade level and section
  Future<List<Map<String, dynamic>>> getStudentsBySection(String gradeLevel, String section, [String? schoolYear]) async {
    final year = schoolYear ?? await getActiveSchoolYear();
    try {
      final results = await Supabase.instance.client.from('students')
          .select()
          .eq('grade_level', gradeLevel)
          .eq('section', section)
          .eq('school_year', year)
          .eq('enrollment_status', 'Enrolled')
          .order('name', ascending: true);
      return List<Map<String, dynamic>>.from(results);
    } catch (e) {
      final results = await Supabase.instance.client.from('students')
          .select()
          .eq('grade_level', gradeLevel)
          .eq('section', section)
          .eq('enrollment_status', 'Enrolled')
          .order('name', ascending: true);
      return List<Map<String, dynamic>>.from(results);
    }
  }

  // Save or update a score
  Future<void> saveScore(Map<String, dynamic> scoreData) async {
    final existing = await Supabase.instance.client.from('scores')
        .select()
        .eq('student_id', scoreData['student_id'])
        .eq('subject_code', scoreData['subject_code'])
        .eq('category', scoreData['category'])
        .eq('item_label', scoreData['item_label'])
        .eq('grading_period', scoreData['grading_period'])
        .limit(1);

    if (existing.isNotEmpty) {
      await Supabase.instance.client.from('scores').update(scoreData).eq('id', existing.first['id']);
    } else {
      await Supabase.instance.client.from('scores').insert(scoreData);
    }
  }

  // Delete score (when textfield is cleared)
  Future<void> deleteScore({
    required String studentId,
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String category,
    required String itemLabel,
    required String gradingPeriod,
    String? schoolYear,
  }) async {
    final aliases = getPeriodAliases(gradingPeriod);
    final rawSid = studentId.trim();
    final cleanSid = rawSid.replaceAll(RegExp(r'[\s\-]'), '');
    final altSid = (cleanSid.length == 9 && RegExp(r'^\d{9}$').hasMatch(cleanSid))
        ? '${cleanSid.substring(0, 2)}-${cleanSid.substring(2, 6)}-${cleanSid.substring(6)}'
        : cleanSid;
    final idCandidates = {rawSid, cleanSid, altSid}.where((s) => s.isNotEmpty).toList();

    for (final p in aliases) {
      for (final sid in idCandidates) {
        try {
          var query = Supabase.instance.client.from('scores')
              .delete()
              .eq('student_id', sid)
              .eq('subject_code', subjectCode)
              .eq('section_name', sectionName)
              .eq('grade_level', gradeLevel)
              .eq('category', category)
              .eq('item_label', itemLabel)
              .eq('grading_period', p);
          if (schoolYear != null && schoolYear.isNotEmpty) {
            query = query.eq('school_year', schoolYear);
          }
          await query;
        } catch (e) {
          print('Note: deleteScore: ');
        }
      }
    }
  }

  /// Returns all equivalent naming aliases for a grading period.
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

  // Clear scores for class before batch import to guarantee clean overwrite on re-import
  Future<void> clearScoresForClassPeriod({
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String gradingPeriod,
    String? schoolYear,
  }) async {
    final aliases = getPeriodAliases(gradingPeriod);
    final hasSchoolYear = schoolYear != null && schoolYear.trim().isNotEmpty;
    try {
      var query = Supabase.instance.client.from('scores')
          .delete()
          .eq('subject_code', subjectCode)
          .eq('section_name', sectionName)
          .eq('grade_level', gradeLevel)
          .inFilter('grading_period', aliases);
      if (hasSchoolYear) {
        query = query.eq('school_year', schoolYear.trim());
      }
      await query;
    } catch (e) {
      if (hasSchoolYear && e.toString().toLowerCase().contains('school_year')) {
        try {
          await Supabase.instance.client.from('scores')
              .delete()
              .eq('subject_code', subjectCode)
              .eq('section_name', sectionName)
              .eq('grade_level', gradeLevel)
              .inFilter('grading_period', aliases);
        } catch (fallbackErr) {
          print('Note: clearScoresForClassPeriod fallback delete: $fallbackErr');
        }
      } else {
        print('Note: clearScoresForClassPeriod delete: $e');
      }
    }
  }

  // Get all scores for a student by email
  Future<List<Map<String, dynamic>>> getStudentAllScores(String email, [String? schoolYear]) async {
    final s = await getStudentByEmail(email);
    if (s != null) {
      final year = schoolYear ?? await getActiveSchoolYear();
      try {
        final results = await Supabase.instance.client.from('scores')
            .select()
            .eq('student_id', s['student_id'])
            .eq('school_year', year);
        return List<Map<String, dynamic>>.from(results);
      } catch (e) {
        final results = await Supabase.instance.client.from('scores')
            .select()
            .eq('student_id', s['student_id']);
        return List<Map<String, dynamic>>.from(results);
      }
    }
    return [];
  }

  // Get scores for a specific class/subject/category/item/period (with alias fallback)
  Future<List<Map<String, dynamic>>> getScores({
    required String subjectCode,
    required String category,
    required String itemLabel,
    required String gradingPeriod,
    String? sectionName,
    String? gradeLevel,
  }) async {
    final periodAliases = getPeriodAliases(gradingPeriod);
    final catAliases = getCategoryAliases(category);
    final itmAliases = getItemAliases(category, itemLabel);

    var query = Supabase.instance.client.from('scores')
        .select()
        .eq('subject_code', subjectCode)
        .inFilter('category', catAliases)
        .inFilter('item_label', itmAliases)
        .inFilter('grading_period', periodAliases);

    if (sectionName != null && sectionName.isNotEmpty) {
      query = query.eq('section_name', sectionName);
    }
    if (gradeLevel != null && gradeLevel.isNotEmpty) {
      query = query.eq('grade_level', gradeLevel);
    }

    final results = await query.order('student_name', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get all scores for a student in a subject/period
  Future<List<Map<String, dynamic>>> getScoresByStudentSubjectPeriod({
    required String studentId,
    required String subjectCode,
    required String gradingPeriod,
  }) async {
    final results = await Supabase.instance.client.from('scores')
        .select()
        .eq('student_id', studentId)
        .eq('subject_code', subjectCode)
        .eq('grading_period', gradingPeriod);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get all scores for a student by ID
  Future<List<Map<String, dynamic>>> getScoresByStudentId(String studentId) async {
    final results = await Supabase.instance.client.from('scores').select().eq('student_id', studentId);
    return List<Map<String, dynamic>>.from(results);
  }

  // Calculate General Average for a student (Using Official K-12 Formula)
  Future<Map<String, dynamic>> getStudentGradesSummary(String studentId) async {
    double lowestGrade = 100.0;
    final initialResults = await Future.wait([
      getScoresByStudentId(studentId),
      Supabase.instance.client.from('students').select().eq('student_id', studentId).limit(1),
    ]);

    final rawScores = initialResults[0];
    final studentQuery = initialResults[1];
    if (rawScores.isEmpty || studentQuery.isEmpty) {
      return {'average': 'N/A', 'lowest_grade': 100.0};
    }

    final gradeLevel = studentQuery[0]['grade_level'].toString();
    final section = studentQuery[0]['section'].toString();

    // Group scores by subject_code and grading_period
    Map<String, Map<String, List<Map<String, dynamic>>>> groupedScores = {};
    for (var r in rawScores) {
      final subj = r['subject_code']?.toString() ?? '';
      final period = r['grading_period']?.toString() ?? '';
      if (subj.isEmpty || period.isEmpty) continue;
      groupedScores.putIfAbsent(subj, () => {});
      groupedScores[subj]!.putIfAbsent(period, () => []);
      groupedScores[subj]![period]!.add(r);
    }

    if (groupedScores.isEmpty) return {'average': 'N/A', 'lowest_grade': 100.0};

    // Batch-fetch attendance across all subjects and pre-fetch setups/transmutation tables concurrently
    final subjList = groupedScores.keys.toList();
    final subjClassNames = subjList.map((subj) => '$subj - $gradeLevel - $section').toList();

    final attendanceFuture = Supabase.instance.client
        .from('attendance')
        .select('class_name, date, student_id, status')
        .inFilter('class_name', subjClassNames);

    final setupFutures = <String, Future<Map<String, dynamic>?>>{};
    final transFutures = <String, Future<EcrTransmutationTable?>>{};
    for (final subj in subjList) {
      transFutures[subj] = getTransmutationTable(subj, section);
      for (final period in groupedScores[subj]!.keys) {
        setupFutures['$subj|$period'] = getAssessmentSetup(
          subjectCode: subj,
          sectionName: section,
          gradeLevel: gradeLevel,
          gradingPeriod: period,
        );
      }
    }

    final allAttendanceRows = List<Map<String, dynamic>>.from(await attendanceFuture as List);
    final setupEntries = await Future.wait(
      setupFutures.entries.map((e) async => MapEntry(e.key, await e.value)),
    );
    final transEntries = await Future.wait(
      transFutures.entries.map((e) async => MapEntry(e.key, await e.value)),
    );

    final setupsByKey = Map<String, Map<String, dynamic>?>.fromEntries(setupEntries);
    final transBySubj = Map<String, EcrTransmutationTable?>.fromEntries(transEntries);

    final Map<String, List<Map<String, dynamic>>> attendanceByClass = {};
    for (final row in allAttendanceRows) {
      final cn = row['class_name']?.toString() ?? '';
      attendanceByClass.putIfAbsent(cn, () => []).add(row);
    }

    double sumFinals = 0;
    int countFinals = 0;

    for (var subj in subjList) {
      double sumQ = 0;
      int countQ = 0;

      // Compute attendance specific to this subject
      final subjClassName = '$subj - $gradeLevel - $section';
      final subjAttendance = attendanceByClass[subjClassName] ?? const [];
      final uniqueDates = subjAttendance.map((r) => r['date'].toString()).toSet();
      final totalClassDays = uniqueDates.length;

      double attendancePct = 100.0; // Default to 100% if no classes recorded
      if (totalClassDays > 0) {
        final studentAtt = subjAttendance.where((r) => r['student_id'].toString() == studentId).toList();
        double points = 0.0;
        for (final record in studentAtt) {
          final status = record['status']?.toString() ?? '';
          if (status == 'Present' || status == 'Excused') points += 1.0;
          else if (status == 'Late') points += 0.5;
        }
        attendancePct = (points / totalClassDays) * 100;
      }

      final transTable = transBySubj[subj];

      for (var period in groupedScores[subj]!.keys) {
        final scores = groupedScores[subj]![period]!;
        final setup = setupsByKey['$subj|$period'];

        if (setup != null) {
          // Calculate weighted grade using setup
          double earned = 0.0;
          double totalWeight = 0.0;
          
          double wWW = (setup['ww_weight'] as num?)?.toDouble() ?? 0.0;
          double wPT = (setup['pt_weight'] as num?)?.toDouble() ?? 0.0;
          double wTE = (setup['te_weight'] as num?)?.toDouble() ?? 0.0;
          double wAtt = (setup['attendance_weight'] as num?)?.toDouble() ?? 0.0;

          double catAvg(String cat) {
            int maxItems = 999;
            if (cat == 'Written Works') maxItems = (setup['ww_items'] as num?)?.toInt() ?? 999;
            else if (cat == 'Performance Tasks') maxItems = (setup['pt_items'] as num?)?.toInt() ?? 999;
            else if (cat == 'Term Exams') maxItems = (setup['te_items'] as num?)?.toInt() ?? 999;

            var filtered = scores.where((r) {
              final itemCat = r['category']?.toString() ?? '';
              final itemLabel = r['item_label']?.toString() ?? '';
              if (itemCat != cat) return false;
              int? num = int.tryParse(itemLabel.replaceAll(RegExp(r'[^0-9]'), ''));
              if (num != null && num > maxItems) return false;
              return true;
            }).toList();

            if (filtered.isEmpty) return -1.0;
            double t = 0, m = 0;
            for (var r in filtered) {
              t += (r['score'] as num?)?.toDouble() ?? 0;
              m += (r['total_score'] as num?)?.toDouble() ?? 0;
            }
            if (m == 0) return 0.0;
            return (t / m) * 100;
          }

          final wwAvg = catAvg('Written Works');
          if (wwAvg >= 0 && wWW > 0) { earned += wwAvg * (wWW / 100); totalWeight += (wWW / 100); }
          final ptAvg = catAvg('Performance Tasks');
          if (ptAvg >= 0 && wPT > 0) { earned += ptAvg * (wPT / 100); totalWeight += (wPT / 100); }
          final teAvg = catAvg('Term Exams');
          if (teAvg >= 0 && wTE > 0) { earned += teAvg * (wTE / 100); totalWeight += (wTE / 100); }
          
          if (wAtt > 0) { earned += attendancePct * (wAtt / 100); totalWeight += (wAtt / 100); }

          if (totalWeight > 0) {
            double initialGrade = earned / totalWeight;
            sumQ += transmuteGrade(initialGrade, customTable: transTable);
            countQ++;
          }
        } else {
          // Fallback if no setup is available
          double t = 0, m = 0;
          for (var r in scores) {
            t += (r['score'] as num?)?.toDouble() ?? 0;
            m += (r['total_score'] as num?)?.toDouble() ?? 0;
          }
          if (m > 0) {
            double initialGrade = (t / m) * 100;
            sumQ += transmuteGrade(initialGrade, customTable: transTable);
            countQ++;
          }
        }
      }

      if (countQ > 0) {
        double subjectGrade = sumQ / countQ;
        if (subjectGrade < lowestGrade) lowestGrade = subjectGrade;
        sumFinals += subjectGrade;
        countFinals++;
      }
    }

    if (countFinals == 0) return {'average': 'N/A', 'lowest_grade': 100.0};
    return {
      'average': (sumFinals / countFinals).toStringAsFixed(1),
      'lowest_grade': lowestGrade,
    };
  }

  /// Batch version of [getStudentGradesSummary] — computes grade summaries for
  /// multiple students using chunked/paginated batch queries and concurrent
  /// metadata lookups instead of N sequential per-student queries.
  Future<Map<String, Map<String, dynamic>>> getBatchStudentGradesSummaries(
    List<Map<String, dynamic>> students,
  ) async {
    final Map<String, Map<String, dynamic>> out = {};
    if (students.isEmpty) return out;

    final Map<String, Map<String, dynamic>> studentById = {};
    for (final student in students) {
      final sid = student['student_id']?.toString() ?? '';
      if (sid.isEmpty) continue;
      studentById.putIfAbsent(sid, () => student);
      out[sid] = {
        'average': 'N/A',
        'lowest_grade': 100.0,
        'is_at_risk': false,
        'ew_triggered': false,
        'risk_badge': 'On-Track',
        'risk_details': <String>[],
        'missed_count': 0,
        'sub_passing_count': 0,
      };
    }

    final studentIds = studentById.keys.toList();
    if (studentIds.isEmpty) return out;

    // 1. Fetch all scores across studentIds in bounded concurrent chunks,
    //    paginated past PostgREST's 1,000-row cap.
    const int idChunkSize = 50;
    const int pageSize = 1000;
    final List<Future<List<Map<String, dynamic>>>> scoreChunkFutures = [];
    for (int i = 0; i < studentIds.length; i += idChunkSize) {
      final chunk = studentIds.sublist(
        i,
        (i + idChunkSize > studentIds.length) ? studentIds.length : i + idChunkSize,
      );
      scoreChunkFutures.add(() async {
        final List<Map<String, dynamic>> chunkScores = [];
        int page = 0;
        bool hasMore = true;
        while (hasMore) {
          final pageResults = await Supabase.instance.client
              .from('scores')
              .select('student_id, subject_code, grading_period, category, item_label, score, total_score')
              .inFilter('student_id', chunk)
              .range(page * pageSize, (page + 1) * pageSize - 1);
          final list = List<Map<String, dynamic>>.from(pageResults);
          chunkScores.addAll(list);
          if (list.length < pageSize) {
            hasMore = false;
          } else {
            page++;
          }
        }
        return chunkScores;
      }());
    }

    final scoreChunks = await Future.wait(scoreChunkFutures);

    // 2. Group scores by student_id -> subject_code -> grading_period
    final Map<String, Map<String, Map<String, List<Map<String, dynamic>>>>> scoresByStudent = {};
    for (final chunk in scoreChunks) {
      for (final r in chunk) {
        final sid = r['student_id']?.toString() ?? '';
        final subj = r['subject_code']?.toString() ?? '';
        final period = r['grading_period']?.toString() ?? '';
        if (sid.isEmpty || subj.isEmpty || period.isEmpty) continue;
        scoresByStudent
            .putIfAbsent(sid, () => {})
            .putIfAbsent(subj, () => {})
            .putIfAbsent(period, () => [])
            .add(r);
      }
    }

    if (scoresByStudent.isEmpty) return out;

    // 3. Collect unique class names, setup lookup tuples, and transmutation keys
    final Set<String> uniqueClassNames = {};
    final Map<String, ({String subj, String section, String grade, String period})> uniqueSetups = {};
    final Map<String, ({String subj, String section})> uniqueTrans = {};

    for (final entry in scoresByStudent.entries) {
      final sid = entry.key;
      final student = studentById[sid];
      if (student == null) continue;
      final gradeLevel = student['grade_level']?.toString() ?? '';
      final section = student['section']?.toString() ?? '';

      for (final subjEntry in entry.value.entries) {
        final subj = subjEntry.key;
        uniqueClassNames.add('$subj - $gradeLevel - $section');
        uniqueTrans.putIfAbsent('$subj|$section', () => (subj: subj, section: section));

        for (final period in subjEntry.value.keys) {
          final setupKey = _assessmentSetupCacheKey(
            subjectCode: subj,
            sectionName: section,
            gradeLevel: gradeLevel,
            gradingPeriod: period,
          );
          uniqueSetups.putIfAbsent(
            setupKey,
            () => (subj: subj, section: section, grade: gradeLevel, period: period),
          );
        }
      }
    }

    // 4. Fetch attendance, setups, and transmutation tables concurrently
    final classNameList = uniqueClassNames.toList();
    final List<Future<List<Map<String, dynamic>>>> attChunkFutures = [];
    for (int i = 0; i < classNameList.length; i += idChunkSize) {
      final chunk = classNameList.sublist(
        i,
        (i + idChunkSize > classNameList.length) ? classNameList.length : i + idChunkSize,
      );
      attChunkFutures.add(() async {
        final List<Map<String, dynamic>> chunkAtt = [];
        int page = 0;
        bool hasMore = true;
        while (hasMore) {
          final pageResults = await Supabase.instance.client
              .from('attendance')
              .select('class_name, date, student_id, status')
              .inFilter('class_name', chunk)
              .range(page * pageSize, (page + 1) * pageSize - 1);
          final list = List<Map<String, dynamic>>.from(pageResults);
          chunkAtt.addAll(list);
          if (list.length < pageSize) {
            hasMore = false;
          } else {
            page++;
          }
        }
        return chunkAtt;
      }());
    }

    final setupFutures = uniqueSetups.entries.map((e) async {
      final setup = await getAssessmentSetup(
        subjectCode: e.value.subj,
        sectionName: e.value.section,
        gradeLevel: e.value.grade,
        gradingPeriod: e.value.period,
      );
      return MapEntry(e.key, setup);
    });

    final transFutures = uniqueTrans.entries.map((e) async {
      final table = await getTransmutationTable(e.value.subj, e.value.section);
      return MapEntry(e.key, table);
    });

    final parallelResults = await Future.wait([
      Future.wait(attChunkFutures),
      Future.wait(setupFutures),
      Future.wait(transFutures),
    ]);

    final attChunks = parallelResults[0] as List<List<Map<String, dynamic>>>;
    final setupsByKey = Map<String, Map<String, dynamic>?>.fromEntries(
      parallelResults[1] as List<MapEntry<String, Map<String, dynamic>?>>,
    );
    final transByKey = Map<String, EcrTransmutationTable?>.fromEntries(
      parallelResults[2] as List<MapEntry<String, EcrTransmutationTable?>>,
    );

    // 5. Pre-aggregate attendance dates and student points in O(A)
    final Map<String, Set<String>> classDates = {};
    final Map<String, Map<String, double>> studentClassPoints = {};
    for (final chunk in attChunks) {
      for (final row in chunk) {
        final cn = row['class_name']?.toString() ?? '';
        if (cn.isEmpty) continue;
        final dateStr = row['date']?.toString() ?? '';
        classDates.putIfAbsent(cn, () => <String>{}).add(dateStr);

        final sid = row['student_id']?.toString() ?? '';
        if (sid.isEmpty) continue;
        final status = row['status']?.toString() ?? '';
        double pts = 0.0;
        if (status == 'Present' || status == 'Excused') {
          pts = 1.0;
        } else if (status == 'Late') {
          pts = 0.5;
        }
        if (pts > 0) {
          final bySid = studentClassPoints.putIfAbsent(cn, () => {});
          bySid[sid] = (bySid[sid] ?? 0.0) + pts;
        }
      }
    }

    // 6. Compute per-student summary in memory using identical K-12 rules
    for (final entry in scoresByStudent.entries) {
      final sid = entry.key;
      final student = studentById[sid];
      if (student == null) continue;

      final gradeLevel = student['grade_level']?.toString() ?? '';
      final section = student['section']?.toString() ?? '';
      final groupedScores = entry.value;

      double lowestGrade = 100.0;
      double sumFinals = 0;
      int countFinals = 0;
      bool anyRuleA = false;
      bool anyRuleB = false;
      int totalMissed = 0;
      int totalSubPassing = 0;
      final List<String> riskDetails = [];

      for (final subj in groupedScores.keys) {
        double sumQ = 0;
        int countQ = 0;

        final subjClassName = '$subj - $gradeLevel - $section';
        final totalClassDays = classDates[subjClassName]?.length ?? 0;
        final double attendancePct = totalClassDays > 0
            ? ((studentClassPoints[subjClassName]?[sid] ?? 0.0) / totalClassDays) * 100
            : 100.0;

        final transTable = transByKey['$subj|$section'];

        for (final period in groupedScores[subj]!.keys) {
          final scores = groupedScores[subj]![period]!;
          final ew = EarlyWarningService.evaluateScores(
            studentId: sid,
            studentName: student['name']?.toString() ?? 'Student',
            subjectCode: subj,
            gradingPeriod: period,
            studentScores: scores,
          );
          totalMissed += ew.missedCount;
          totalSubPassing += ew.subPassingCount;
          if (ew.isRuleATriggered) anyRuleA = true;
          if (ew.isRuleBTriggered) anyRuleB = true;
          if (ew.isAtRisk) {
            for (final d in ew.details) {
              riskDetails.add('$subj ($period): $d');
            }
          }

          final setupKey = _assessmentSetupCacheKey(
            subjectCode: subj,
            sectionName: section,
            gradeLevel: gradeLevel,
            gradingPeriod: period,
          );
          final setup = setupsByKey[setupKey];

          if (setup != null) {
            double earned = 0.0;
            double totalWeight = 0.0;

            final double wWW = (setup['ww_weight'] as num?)?.toDouble() ?? 0.0;
            final double wPT = (setup['pt_weight'] as num?)?.toDouble() ?? 0.0;
            final double wTE = (setup['te_weight'] as num?)?.toDouble() ?? 0.0;
            final double wAtt = (setup['attendance_weight'] as num?)?.toDouble() ?? 0.0;

            double catAvg(String cat) {
              int maxItems = 999;
              if (cat == 'Written Works') {
                maxItems = (setup['ww_items'] as num?)?.toInt() ?? 999;
              } else if (cat == 'Performance Tasks') {
                maxItems = (setup['pt_items'] as num?)?.toInt() ?? 999;
              } else if (cat == 'Term Exams') {
                maxItems = (setup['te_items'] as num?)?.toInt() ?? 999;
              }

              final filtered = scores.where((r) {
                final itemCat = r['category']?.toString() ?? '';
                final itemLabel = r['item_label']?.toString() ?? '';
                if (itemCat != cat) return false;
                final int? num = int.tryParse(itemLabel.replaceAll(RegExp(r'[^0-9]'), ''));
                if (num != null && num > maxItems) return false;
                return true;
              }).toList();

              if (filtered.isEmpty) return -1.0;
              double t = 0, m = 0;
              for (final r in filtered) {
                t += (r['score'] as num?)?.toDouble() ?? 0;
                m += (r['total_score'] as num?)?.toDouble() ?? 0;
              }
              if (m == 0) return 0.0;
              return (t / m) * 100;
            }

            final wwAvg = catAvg('Written Works');
            if (wwAvg >= 0 && wWW > 0) {
              earned += wwAvg * (wWW / 100);
              totalWeight += (wWW / 100);
            }
            final ptAvg = catAvg('Performance Tasks');
            if (ptAvg >= 0 && wPT > 0) {
              earned += ptAvg * (wPT / 100);
              totalWeight += (wPT / 100);
            }
            final teAvg = catAvg('Term Exams');
            if (teAvg >= 0 && wTE > 0) {
              earned += teAvg * (wTE / 100);
              totalWeight += (wTE / 100);
            }
            if (wAtt > 0) {
              earned += attendancePct * (wAtt / 100);
              totalWeight += (wAtt / 100);
            }

            if (totalWeight > 0) {
              final double initialGrade = earned / totalWeight;
              sumQ += transmuteGrade(initialGrade, customTable: transTable);
              countQ++;
            }
          } else {
            double t = 0, m = 0;
            for (final r in scores) {
              t += (r['score'] as num?)?.toDouble() ?? 0;
              m += (r['total_score'] as num?)?.toDouble() ?? 0;
            }
            if (m > 0) {
              final double initialGrade = (t / m) * 100;
              sumQ += transmuteGrade(initialGrade, customTable: transTable);
              countQ++;
            }
          }
        }

        if (countQ > 0) {
          final double subjectGrade = sumQ / countQ;
          if (subjectGrade < lowestGrade) lowestGrade = subjectGrade;
          sumFinals += subjectGrade;
          countFinals++;
        }
      }

      final bool ewTriggered = anyRuleA || anyRuleB;
      final double overallAvg = countFinals > 0 ? (sumFinals / countFinals) : 0.0;
      final bool hasLowGrade = (countFinals > 0 && overallAvg < 75.0) || lowestGrade < 75.0;
      final bool isAtRisk = ewTriggered || hasLowGrade;

      String riskBadge = 'On-Track';
      if (anyRuleA && anyRuleB) {
        riskBadge = 'At-Risk (Dual Factors)';
      } else if (anyRuleA) {
        riskBadge = 'At-Risk (Non-Submission)';
      } else if (anyRuleB) {
        riskBadge = 'At-Risk (Sub-Passing)';
      } else if (hasLowGrade) {
        riskBadge = 'At-Risk (Low Grade)';
      }

      if (countFinals > 0 || ewTriggered) {
        out[sid] = {
          'average': countFinals > 0 ? overallAvg.toStringAsFixed(1) : 'N/A',
          'lowest_grade': lowestGrade,
          'is_at_risk': isAtRisk,
          'ew_triggered': ewTriggered,
          'risk_badge': riskBadge,
          'risk_details': riskDetails,
          'missed_count': totalMissed,
          'sub_passing_count': totalSubPassing,
        };
      }
    }

    return out;
  }


  // Get all scores for a subject/section/period (for class-wide evaluation)
  Future<List<Map<String, dynamic>>> getScoresForClass({
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String gradingPeriod,
    String? schoolYear,
    bool filterBySetup = true,
  }) async {
    final aliases = getPeriodAliases(gradingPeriod);
    final year = (schoolYear != null && schoolYear.isNotEmpty)
        ? schoolYear
        : await getActiveSchoolYear();
    List<Map<String, dynamic>> rawScores = [];
    try {
      final results = await Supabase.instance.client.from('scores')
          .select()
          .eq('subject_code', subjectCode)
          .eq('section_name', sectionName)
          .eq('grade_level', gradeLevel)
          .inFilter('grading_period', aliases)
          .eq('school_year', year)
          .order('student_name', ascending: true);
      rawScores = List<Map<String, dynamic>>.from(results);
    } catch (e) {
      try {
        final results = await Supabase.instance.client.from('scores')
            .select()
            .eq('subject_code', subjectCode)
            .eq('section_name', sectionName)
            .eq('grade_level', gradeLevel)
            .inFilter('grading_period', aliases)
            .order('student_name', ascending: true);
        rawScores = List<Map<String, dynamic>>.from(results);
      } catch (e2) {
        print('Note: getScoresForClass query: $e2');
      }
    }

    if (!filterBySetup) return rawScores;

    try {
      final setup = await getAssessmentSetup(
        subjectCode: subjectCode,
        sectionName: sectionName,
        gradeLevel: gradeLevel,
        gradingPeriod: gradingPeriod,
      );
      if (setup == null) return rawScores;

      final Set<String> activeAliases = {};
      void addLabelsWithCategory(dynamic data, int count, String prefix, String category) {
        final List<String> labels = [];
        if (data != null && data is String) {
          try {
            final decoded = jsonDecode(data);
            if (decoded is List && decoded.isNotEmpty) {
              labels.addAll(decoded.map((e) => e.toString()));
            }
          } catch (_) {}
        } else if (data is List && data.isNotEmpty) {
          labels.addAll(data.map((e) => e.toString()));
        }
        if (labels.isEmpty) {
          for (int i = 1; i <= count; i++) {
            labels.add('$prefix $i');
          }
        }
        for (final l in labels) {
          activeAliases.add(l.toLowerCase().trim());
          activeAliases.addAll(getItemAliases(category, l).map((a) => a.toLowerCase().trim()));
        }
      }

      final wwCount = (setup['ww_items'] as num?)?.toInt() ?? 10;
      final ptCount = (setup['pt_items'] as num?)?.toInt() ?? 10;
      final teCount = (setup['te_items'] as num?)?.toInt() ?? 1;

      addLabelsWithCategory(setup['ww_labels'], wwCount, 'Written Works', 'Written Works');
      addLabelsWithCategory(setup['pt_labels'], ptCount, 'Performance Tasks', 'Performance Tasks');
      addLabelsWithCategory(setup['te_labels'], teCount, 'Term Exams', 'Term Exams');

      if (activeAliases.isEmpty) return rawScores;

      return rawScores.where((r) {
        final label = (r['item_label']?.toString() ?? '').toLowerCase().trim();
        return activeAliases.contains(label);
      }).toList();
    } catch (_) {
      return rawScores;
    }
  }

  // Save (upsert) assessment setup for a class/period and prune orphaned scores
  Future<void> saveAssessmentSetup(Map<String, dynamic> data) async {
    final aliases = getPeriodAliases(data['grading_period']?.toString() ?? '');
    for (final p in aliases) {
      try {
        await Supabase.instance.client.from('assessment_setups')
            .delete()
            .eq('subject_code', data['subject_code'])
            .eq('section_name', data['section_name'])
            .eq('grade_level', data['grade_level'])
            .eq('grading_period', p);
      } catch (e) {
        print('Note: saveAssessmentSetup delete alias $p: $e');
      }
    }
    
    await Supabase.instance.client.from('assessment_setups').insert(data);

    // Prune any scores whose item_label is no longer in the newly saved active labels
    try {
      final Set<String> activeLabels = {};
      void addLabels(dynamic field, int count, String prefix) {
        if (field != null && field is String) {
          try {
            final decoded = jsonDecode(field);
            if (decoded is List && decoded.isNotEmpty) {
              activeLabels.addAll(decoded.map((e) => e.toString()));
              return;
            }
          } catch (_) {}
        } else if (field is List && field.isNotEmpty) {
          activeLabels.addAll(field.map((e) => e.toString()));
          return;
        }
        for (int i = 1; i <= count; i++) {
          activeLabels.add('$prefix $i');
        }
      }

      final wwCount = (data['ww_items'] as num?)?.toInt() ?? 10;
      final ptCount = (data['pt_items'] as num?)?.toInt() ?? 10;
      final teCount = (data['te_items'] as num?)?.toInt() ?? 1;

      addLabels(data['ww_labels'], wwCount, 'Written Works');
      addLabels(data['pt_labels'], ptCount, 'Performance Tasks');
      addLabels(data['te_labels'], teCount, 'Term Exams');

      if (activeLabels.isNotEmpty) {
        final existing = await Supabase.instance.client.from('scores')
            .select('id, item_label')
            .eq('subject_code', data['subject_code'])
            .eq('section_name', data['section_name'])
            .eq('grade_level', data['grade_level'])
            .eq('grading_period', data['grading_period']);

        final orphanedIds = existing
            .where((r) => !activeLabels.contains(r['item_label']?.toString() ?? ''))
            .map((r) => r['id'])
            .where((id) => id != null)
            .toList();

        if (orphanedIds.isNotEmpty) {
          await Supabase.instance.client
              .from('scores')
              .delete()
              .inFilter('id', orphanedIds);
        }
      }
    } catch (e) {
      print('Note: saveAssessmentSetup score pruning: $e');
    }
    invalidateAssessmentSetupCache();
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

  // Get assessment setup for a specific class and period (with short-lived TTL cache)
  Future<Map<String, dynamic>?> getAssessmentSetup({
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String gradingPeriod,
    bool forceRefresh = false,
  }) async {
    final cacheKey = _assessmentSetupCacheKey(
      subjectCode: subjectCode,
      sectionName: sectionName,
      gradeLevel: gradeLevel,
      gradingPeriod: gradingPeriod,
    );
    if (!forceRefresh) {
      final cached = _assessmentSetupCache[cacheKey];
      if (cached != null && !cached.isExpired) {
        return cached.value != null ? Map<String, dynamic>.from(cached.value!) : null;
      }
    }

    final aliases = getPeriodAliases(gradingPeriod);
    final results = await Supabase.instance.client.from('assessment_setups')
        .select()
        .eq('subject_code', subjectCode)
        .eq('section_name', sectionName)
        .eq('grade_level', gradeLevel)
        .inFilter('grading_period', aliases)
        .order('created_at', ascending: false)
        .limit(1);
    final map = results.isNotEmpty ? Map<String, dynamic>.from(results.first) : null;
    _assessmentSetupCache[cacheKey] = _TimedCacheEntry(
      map != null ? Map<String, dynamic>.from(map) : null,
      DateTime.now().add(_entityCacheTtl),
    );
    return map;
  }

  // Add Subject / Class
  Future<void> addSubjectClass(Map<String, dynamic> subjectClassData) async {
    final activeYear = await getActiveSchoolYear();
    final dataToInsert = Map<String, dynamic>.from(subjectClassData);
    if (!dataToInsert.containsKey('school_year') || dataToInsert['school_year'] == null) {
      dataToInsert['school_year'] = activeYear;
    }
    await Supabase.instance.client.from('subjects_classes').insert(dataToInsert);
  }

  // Update Subject / Class
  Future<void> updateSubjectClass(int id, Map<String, dynamic> subjectClassData) async {
    await Supabase.instance.client.from('subjects_classes').update(subjectClassData).eq('id', id);
  }

  // Delete Subject / Class
  Future<void> deleteSubjectClass(int id) async {
    await Supabase.instance.client.from('subjects_classes').delete().eq('id', id);
  }

  // Get all active Subjects / Classes
  Future<List<Map<String, dynamic>>> getSubjectClasses() async {
    final results = await Supabase.instance.client.from('subjects_classes').select().eq('is_active', 1).order('id', ascending: false);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get archived Subjects / Classes
  Future<List<Map<String, dynamic>>> getArchivedSubjectClasses() async {
    final results = await Supabase.instance.client.from('subjects_classes').select().eq('is_active', 0).order('id', ascending: false);
    return List<Map<String, dynamic>>.from(results);
  }

  // Soft delete Subject / Class (with retention timestamp)
  Future<void> softDeleteSubjectClass(int id, {String? subjectCode}) async {
    final updateData = {
      'is_active': 0,
      'deleted_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      if (id > 0) {
        await Supabase.instance.client.from('subjects_classes').update(updateData).eq('id', id);
      } else if (subjectCode != null && subjectCode.isNotEmpty) {
        await Supabase.instance.client.from('subjects_classes').update(updateData).eq('subject_code', subjectCode);
      }
    } catch (e) {
      // Fallback if deleted_at column does not exist yet in Supabase schema
      if (id > 0) {
        await Supabase.instance.client.from('subjects_classes').update({'is_active': 0}).eq('id', id);
      } else if (subjectCode != null && subjectCode.isNotEmpty) {
        await Supabase.instance.client.from('subjects_classes').update({'is_active': 0}).eq('subject_code', subjectCode);
      }
    }
  }

  // Restore Subject / Class
  Future<void> restoreSubjectClass(int id, {String? subjectCode}) async {
    final updateData = {
      'is_active': 1,
      'deleted_at': null,
    };
    try {
      if (id > 0) {
        await Supabase.instance.client.from('subjects_classes').update(updateData).eq('id', id);
      } else if (subjectCode != null && subjectCode.isNotEmpty) {
        await Supabase.instance.client.from('subjects_classes').update(updateData).eq('subject_code', subjectCode);
      }
    } catch (e) {
      // Fallback if deleted_at column does not exist yet in Supabase schema
      if (id > 0) {
        await Supabase.instance.client.from('subjects_classes').update({'is_active': 1}).eq('id', id);
      } else if (subjectCode != null && subjectCode.isNotEmpty) {
        await Supabase.instance.client.from('subjects_classes').update({'is_active': 1}).eq('subject_code', subjectCode);
      }
    }
  }

  // Permanently delete Subject / Class
  Future<void> permanentlyDeleteSubjectClass(int id) async {
    await deleteSubjectClass(id);
  }

  // Get classes assigned to a specific teacher (by name)
  Future<List<Map<String, dynamic>>> getSubjectClassesByTeacher(String teacherName, [String? schoolYear]) async {
    final year = schoolYear ?? await getActiveSchoolYear();
    try {
      final results = await Supabase.instance.client.from('subjects_classes')
          .select()
          .eq('assigned_teacher', teacherName)
          .eq('school_year', year)
          .order('id', ascending: false);
      return List<Map<String, dynamic>>.from(results);
    } catch (e) {
      // Fallback if column doesn't exist yet
      final results = await Supabase.instance.client.from('subjects_classes')
          .select()
          .eq('assigned_teacher', teacherName)
          .order('id', ascending: false);
      return List<Map<String, dynamic>>.from(results);
    }
  }

  // Get teacher record by email (used as login username) with short-lived TTL cache
  Future<Map<String, dynamic>?> getTeacherByEmail(String email, {bool forceRefresh = false}) async {
    final key = email.trim().toLowerCase();
    if (!forceRefresh && key.isNotEmpty) {
      final cached = _teacherEmailCache[key];
      if (cached != null && !cached.isExpired) {
        return cached.value != null ? Map<String, dynamic>.from(cached.value!) : null;
      }
    }

    final results = await Supabase.instance.client.from('teachers').select().eq('email', email).limit(1);
    if (results.isNotEmpty) {
      final map = Map<String, dynamic>.from(results.first);
      if (map['profile_picture'] == null || map['profile_picture'].toString().trim().isEmpty) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final cached = prefs.getString('profile_pic_teacher_$email');
          if (cached != null && cached.isNotEmpty) {
            map['profile_picture'] = cached;
          }
        } catch (_) {}
      }
      if (key.isNotEmpty) {
        _teacherEmailCache[key] = _TimedCacheEntry(
          Map<String, dynamic>.from(map),
          DateTime.now().add(_entityCacheTtl),
        );
      }
      return map;
    }
    if (key.isNotEmpty) {
      _teacherEmailCache[key] = _TimedCacheEntry(null, DateTime.now().add(_entityCacheTtl));
    }
    return null;
  }

  // Get teacher record by teacher ID
  Future<Map<String, dynamic>?> getTeacherByTeacherId(String teacherId) async {
    final results = await Supabase.instance.client.from('teachers').select().eq('teacher_id', teacherId).limit(1);
    return results.isNotEmpty ? results.first as Map<String, dynamic> : null;
  }

  // Check subject class duplicate
  Future<Map<String, dynamic>?> checkSubjectClassDuplicate({
    required String subjectCode,
    required String gradeLevel,
    required String sectionName,
    required String teacherName,
    required String schoolYear,
  }) async {
    final results = await Supabase.instance.client.from('subjects_classes')
        .select()
        .eq('subject_code', subjectCode)
        .eq('grade_level', gradeLevel)
        .eq('section_name', sectionName)
        .eq('assigned_teacher', teacherName)
        .eq('school_year', schoolYear)
        .limit(1);
    return results.isNotEmpty ? results.first as Map<String, dynamic> : null;
  }

  // Generate the next teacher ID automatically
  Future<String> generateNextTeacherId() async {
    final results = await Supabase.instance.client.from('teachers').select('teacher_id');
    int maxIdNum = 0;
    final regex = RegExp(r'^TCH-(\d+)$');
    for (var row in results) {
      final tId = row['teacher_id']?.toString() ?? '';
      final match = regex.firstMatch(tId);
      if (match != null) {
        final numStr = match.group(1);
        if (numStr != null) {
          final val = int.tryParse(numStr) ?? 0;
          if (val > maxIdNum) maxIdNum = val;
        }
      }
    }
    final nextIdNum = maxIdNum + 1;
    return 'TCH-${nextIdNum.toString().padLeft(6, '0')}';
  }

  // Add a teacher
  Future<void> addTeacher({
    required String teacherId,
    required String name,
    required String department,
    required String email,
    String? gender,
    String? birthdate,
    String? contactNumber,
    String? address,
    String? specialization,
    String? employmentStatus,
    String? hiringDate,
    String? assignedSection,
  }) async {
    await Supabase.instance.client.from('teachers').insert({
      'teacher_id': teacherId,
      'name': name,
      'department': department,
      'email': email,
      'gender': gender,
      'birthdate': birthdate,
      'contact_number': contactNumber,
      'address': address,
      'specialization': specialization,
      'employment_status': employmentStatus,
      'hiring_date': hiringDate,
      'assigned_section': assignedSection,
    });
    // Automatically create a user account for the teacher (without replacing Admin session)
    try {
      await _invokeAdminManageUser({
        'action': 'create_user',
        'email': email.trim(),
        'password': 'teacher123',
        'role': 'teacher',
        'mustChangePassword': true,
        'conflictOnExisting': false,
      });
    } catch (e) {
      print('Error creating teacher account: $e');
    }
  }

  // Update teacher profile picture path
  Future<void> updateTeacherProfilePicture(String email, String imagePath) async {
    try {
      await Supabase.instance.client.from('teachers').update({'profile_picture': imagePath}).eq('email', email);
    } catch (e) {
      print('Supabase updateTeacherProfilePicture error: $e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (imagePath.isEmpty) {
        await prefs.remove('profile_pic_teacher_$email');
      } else {
        await prefs.setString('profile_pic_teacher_$email', imagePath);
      }
    } catch (_) {}
    invalidateTeacherCache(email);
  }

  // Admin Profile Picture
  Future<void> updateAdminProfilePicture(String email, String imagePath) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (imagePath.isEmpty) {
        await prefs.remove('profile_pic_admin_$email');
      } else {
        await prefs.setString('profile_pic_admin_$email', imagePath);
      }
    } catch (_) {}
  }

  Future<String?> getAdminProfilePicture(String email) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('profile_pic_admin_$email');
    } catch (_) {
      return null;
    }
  }

  // Update a teacher
  Future<void> updateTeacher(
    int id, {
    String? oldEmail,
    String? teacherId,
    String? name,
    String? department,
    String? email,
    String? gender,
    String? birthdate,
    String? contactNumber,
    String? address,
    String? specialization,
    String? employmentStatus,
    String? hiringDate,
    String? assignedSection,
  }) async {
    await Supabase.instance.client.from('teachers').update({
      if (teacherId != null) 'teacher_id': teacherId,
      if (name != null) 'name': name,
      if (department != null) 'department': department,
      if (email != null) 'email': email,
      if (gender != null) 'gender': gender,
      if (birthdate != null) 'birthdate': birthdate,
      if (contactNumber != null) 'contact_number': contactNumber,
      if (address != null) 'address': address,
      if (specialization != null) 'specialization': specialization,
      if (employmentStatus != null) 'employment_status': employmentStatus,
      if (hiringDate != null) 'hiring_date': hiringDate,
      if (assignedSection != null) 'assigned_section': assignedSection,
    }).eq('id', id);

    if (oldEmail != null && email != null && oldEmail != email) {
      try {
        await Supabase.instance.client.rpc('update_user_email', params: {
          'old_email': oldEmail,
          'new_email': email,
        });
      } catch (e) {
        print('Error updating user email via RPC (Teacher): $e');
      }
    }
    invalidateTeacherCache(oldEmail);
    invalidateTeacherCache(email);
  }

  // Delete a teacher
  Future<void> deleteTeacher(int id) async {
    await Supabase.instance.client.from('teachers').delete().eq('id', id);
  }

  // Get all active teachers
  Future<List<Map<String, dynamic>>> getTeachers() async {
    final results = await Supabase.instance.client.from('teachers').select().eq('is_active', 1).order('id', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get archived teachers
  Future<List<Map<String, dynamic>>> getArchivedTeachers() async {
    final results = await Supabase.instance.client.from('teachers').select().eq('is_active', 0).order('id', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Soft delete a teacher (with retention timestamp)
  Future<void> softDeleteTeacher(int id, {String? teacherId}) async {
    final updateData = {
      'is_active': 0,
      'deleted_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      if (id > 0) {
        await Supabase.instance.client.from('teachers').update(updateData).eq('id', id);
      } else if (teacherId != null && teacherId.isNotEmpty) {
        await Supabase.instance.client.from('teachers').update(updateData).eq('teacher_id', teacherId);
      }
    } catch (e) {
      // Fallback if deleted_at column does not exist yet in Supabase schema
      if (id > 0) {
        await Supabase.instance.client.from('teachers').update({'is_active': 0}).eq('id', id);
      } else if (teacherId != null && teacherId.isNotEmpty) {
        await Supabase.instance.client.from('teachers').update({'is_active': 0}).eq('teacher_id', teacherId);
      }
    }
  }

  // Restore a teacher
  Future<void> restoreTeacher(int id, {String? teacherId}) async {
    final updateData = {
      'is_active': 1,
      'deleted_at': null,
    };
    try {
      if (id > 0) {
        await Supabase.instance.client.from('teachers').update(updateData).eq('id', id);
      } else if (teacherId != null && teacherId.isNotEmpty) {
        await Supabase.instance.client.from('teachers').update(updateData).eq('teacher_id', teacherId);
      }
    } catch (e) {
      // Fallback if deleted_at column does not exist yet in Supabase schema
      if (id > 0) {
        await Supabase.instance.client.from('teachers').update({'is_active': 1}).eq('id', id);
      } else if (teacherId != null && teacherId.isNotEmpty) {
        await Supabase.instance.client.from('teachers').update({'is_active': 1}).eq('teacher_id', teacherId);
      }
    }
  }

  // Permanently delete a teacher
  Future<void> permanentlyDeleteTeacher(int id) async {
    await deleteTeacher(id);
    await logAuditEvent(
      action: 'RECORD_DELETED',
      targetType: 'teachers',
      targetId: 'id:$id',
      details: 'Permanently deleted teacher record',
    );
  }

  // ── Retention Policy & Permanent Auto-Purge ──────────────────────────────

  /// Purges (permanently hard-deletes) soft-deleted records that have exceeded the retention time limit (default: 30 days).
  /// Returns a map of counts of purged records.
  Future<Map<String, int>> purgeExpiredArchivedRecords({int retentionDays = 30}) async {
    final cutoff = DateTime.now().toUtc().subtract(Duration(days: retentionDays));
    final cutoffIso = cutoff.toIso8601String();

    Future<int> purgeTable(String table) async {
      try {
        final expired = await Supabase.instance.client
            .from(table)
            .select('id')
            .eq('is_active', 0)
            .not('deleted_at', 'is', null)
            .lte('deleted_at', cutoffIso);
        final ids = expired.map((e) => e['id']).where((id) => id != null).toList();
        if (ids.isNotEmpty) {
          await Supabase.instance.client.from(table).delete().inFilter('id', ids);
          return ids.length;
        }
      } catch (e) {
        print('Error purging expired records from $table: $e');
      }
      return 0;
    }

    final results = await Future.wait([
      purgeTable('students'),
      purgeTable('teachers'),
      purgeTable('subjects_classes'),
    ]);

    final purgedStudents = results[0];
    final purgedTeachers = results[1];
    final purgedSubjects = results[2];

    if (purgedStudents > 0 || purgedTeachers > 0 || purgedSubjects > 0) {
      print('Retention purge completed: $purgedStudents students, $purgedTeachers teachers, $purgedSubjects subjects deleted permanently.');
    }

    return {
      'students': purgedStudents,
      'teachers': purgedTeachers,
      'subjects': purgedSubjects,
    };
  }

  // Old SQLite authentication method (fallback or initial load)
  Future<Map<String, dynamic>?> login(String username, String password) async {
    final hashedPassword = _hashPassword(password);
    final results = await Supabase.instance.client.from('users')
        .select()
        .eq('username', username)
        .eq('password', hashedPassword);
    if (results.isNotEmpty) return results.first as Map<String, dynamic>;
    return null;
  }

  // Fetch user role based on username/email (Used after Firebase/Supabase Auth success)
  Future<Map<String, dynamic>?> getUserByUsername(String username) async {
    final results = await Supabase.instance.client.from('users')
        .select()
        .eq('username', username);
    if (results.isNotEmpty) return results.first as Map<String, dynamic>;
    return null;
  }

  // Method to update password (synced between Supabase Auth and public.users)
  Future<int> updatePassword(String username, String newPassword) async {
    final cleanEmail = username.trim();
    final currentAuthEmail = Supabase.instance.client.auth.currentUser?.email?.toLowerCase();

    if (currentAuthEmail != null && currentAuthEmail == cleanEmail.toLowerCase()) {
      // Self password change: update Auth first (clears must_change_password flag)
      await Supabase.instance.client.auth.updateUser(
        UserAttributes(
          password: newPassword,
          data: {'must_change_password': false},
        ),
      );
      final hashedPassword = _hashPassword(newPassword);
      await Supabase.instance.client
          .from('users')
          .update({'password': hashedPassword})
          .ilike('username', cleanEmail);
    } else {
      // Admin reset for another user: delegate to service_role Edge Function
      await _invokeAdminManageUser({
        'action': 'reset_password',
        'email': cleanEmail,
        'newPassword': newPassword,
      });
      await logAuditEvent(
        action: 'PASSWORD_RESET',
        targetType: 'users',
        targetId: cleanEmail,
        details: 'Admin initiated password reset (must_change_password enabled)',
      );
    }
    return 1;
  }

  // Save or update attendance
  Future<void> saveAttendance(Map<String, dynamic> data) async {
    final activeYear = await getActiveSchoolYear();
    data['school_year'] ??= activeYear;

    final existing = await Supabase.instance.client.from('attendance')
        .select()
        .eq('student_id', data['student_id'])
        .eq('class_name', data['class_name'])
        .eq('date', data['date'])
        .eq('school_year', data['school_year'])
        .limit(1);

    if (existing.isNotEmpty) {
      await Supabase.instance.client.from('attendance').update(data).eq('id', existing.first['id']);
    } else {
      await Supabase.instance.client.from('attendance').insert(data);
    }
  }

  /// Saves or updates an entire class's attendance for a date in 2-3 batch queries
  /// instead of 2N sequential queries.
  Future<void> batchSaveAttendance(
    List<Map<String, dynamic>> records, {
    required String className,
    required String date,
  }) async {
    if (records.isEmpty) return;
    final activeYear = await getActiveSchoolYear();

    final existing = await Supabase.instance.client
        .from('attendance')
        .select('id, student_id')
        .eq('class_name', className)
        .eq('date', date)
        .eq('school_year', activeYear);

    final Map<String, dynamic> existingIdByStudent = {};
    for (final row in existing) {
      final sid = row['student_id']?.toString() ?? '';
      if (sid.isNotEmpty && row['id'] != null) {
        existingIdByStudent[sid] = row['id'];
      }
    }

    final List<Map<String, dynamic>> toUpdate = [];
    final List<Map<String, dynamic>> toInsert = [];

    for (final rec in records) {
      final copy = Map<String, dynamic>.from(rec);
      copy['school_year'] ??= activeYear;
      final sid = copy['student_id']?.toString() ?? '';
      if (existingIdByStudent.containsKey(sid)) {
        copy['id'] = existingIdByStudent[sid];
        toUpdate.add(copy);
      } else {
        toInsert.add(copy);
      }
    }

    if (toUpdate.isNotEmpty) {
      try {
        await Supabase.instance.client.from('attendance').upsert(toUpdate);
      } catch (_) {
        await Future.wait(
          toUpdate.map((row) => Supabase.instance.client.from('attendance').update(row).eq('id', row['id'])),
        );
      }
    }

    if (toInsert.isNotEmpty) {
      try {
        await Supabase.instance.client.from('attendance').insert(toInsert);
      } catch (_) {
        await Future.wait(
          toInsert.map((row) => Supabase.instance.client.from('attendance').insert(row)),
        );
      }
    }
  }

  // Get attendance for a specific class and date
  Future<List<Map<String, dynamic>>> getAttendanceForClassAndDate(String className, String date) async {
    final results = await Supabase.instance.client.from('attendance')
        .select()
        .eq('class_name', className)
        .eq('date', date);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get all unique dates where attendance was taken for a class
  Future<List<String>> getAttendanceDatesForClass(String className) async {
    final results = await Supabase.instance.client.from('attendance')
        .select('date')
        .eq('class_name', className);
    return results.map((row) => row['date'].toString()).toSet().toList();
  }

  // Get all attendance for a specific class (used for grade computation)
  Future<List<Map<String, dynamic>>> getAttendanceForClass(String className) async {
    final results = await Supabase.instance.client.from('attendance')
        .select()
        .eq('class_name', className);
    return List<Map<String, dynamic>>.from(results);
  }

  // Get average attendance for a teacher's classes (single .inFilter query)
  Future<String> getAverageAttendanceForTeacher(String teacherName) async {
    final classes = await getSubjectClassesByTeacher(teacherName);
    if (classes.isEmpty) return '0%';

    final classNames = classes
        .map((c) => '${c['subject_code']} - ${c['grade_level']} - ${c['section_name']}')
        .toSet()
        .toList();

    final results = await Supabase.instance.client
        .from('attendance')
        .select('status')
        .inFilter('class_name', classNames);

    if (results.isEmpty) return '0%';

    final int totalRecords = results.length;
    int presentRecords = 0;
    for (final r in results) {
      final status = r['status'];
      if (status == 'Present' || status == 'Late') {
        presentRecords++;
      }
    }

    final pct = (presentRecords / totalRecords) * 100;
    return '${pct.toStringAsFixed(1)}%';
  }

  // Get teacher stats (Total Classes, Total Students) in parallel
  Future<Map<String, int>> getTeacherStats(String teacherName) async {
    final classes = await getSubjectClassesByTeacher(teacherName);
    final int totalClasses = classes.length;

    final Set<String> seenSections = {};
    final List<Future<List<Map<String, dynamic>>>> sectionFutures = [];
    for (final c in classes) {
      final gradeLevel = c['grade_level']?.toString() ?? '';
      final section = c['section_name']?.toString() ?? '';
      if (gradeLevel.isNotEmpty && section.isNotEmpty) {
        final key = '$gradeLevel|$section';
        if (seenSections.add(key)) {
          sectionFutures.add(getStudentsBySection(gradeLevel, section));
        }
      }
    }

    final sectionLists = await Future.wait(sectionFutures);
    final Set<String> uniqueStudents = {};
    for (final students in sectionLists) {
      for (final s in students) {
        final sId = s['student_id']?.toString() ?? '';
        if (sId.isNotEmpty) {
          uniqueStudents.add(sId);
        }
      }
    }

    return {
      'totalClasses': totalClasses,
      'totalStudents': uniqueStudents.length,
    };
  }

  // Add Announcement
  Future<void> addAnnouncement(Map<String, dynamic> announcementData) async {
    await Supabase.instance.client.from('announcements').insert(announcementData);
  }

  // Get student attendance
  Future<List<Map<String, dynamic>>> getStudentAttendance(String email, [String? schoolYear]) async {
    final s = await getStudentByEmail(email);
    if (s != null) {
      final year = schoolYear ?? await getActiveSchoolYear();
      final results = await Supabase.instance.client.from('attendance')
          .select()
          .eq('student_id', s['student_id'])
          .eq('school_year', year)
          .order('date', ascending: false);
      return List<Map<String, dynamic>>.from(results);
    }
    return [];
  }

  // Get student attendance percentage by student_id
  Future<String> getStudentAttendancePercentage(String studentId, [String? schoolYear]) async {
    final year = schoolYear ?? await getActiveSchoolYear();
    final results = await Supabase.instance.client.from('attendance')
        .select()
        .eq('student_id', studentId)
        .eq('school_year', year);
    
    if (results.isEmpty) return 'No Data';

    int presentOrLate = 0;
    for (var r in results) {
      if (r['status'] == 'Present' || r['status'] == 'Late') {
        presentOrLate++;
      }
    }
    double pct = (presentOrLate / results.length) * 100;
    return '${pct.toStringAsFixed(1)}%';
  }

  // Get student full attendance stats
  Future<Map<String, dynamic>> getStudentAttendanceStats(String studentId, [String? schoolYear]) async {
    final year = schoolYear ?? await getActiveSchoolYear();
    final results = await Supabase.instance.client.from('attendance')
        .select()
        .eq('student_id', studentId)
        .eq('school_year', year);
    
    if (results.isEmpty) {
      return {'total': 0, 'present': 0, 'late': 0, 'absent': 0, 'percentage': 'No Data'};
    }

    int present = 0;
    int late = 0;
    int absent = 0;
    for (var r in results) {
      if (r['status'] == 'Present') present++;
      else if (r['status'] == 'Late') late++;
      else if (r['status'] == 'Absent') absent++;
    }
    double pct = ((present + late) / results.length) * 100;
    return {
      'total': results.length,
      'present': present,
      'late': late,
      'absent': absent,
      'percentage': '${pct.toStringAsFixed(1)}%',
      'present_pct': pct,
    };
  }

  /// Batch version of [getStudentAttendanceStats] — fetches attendance stats for
  /// multiple students in a single `.inFilter('student_id', ...)` query.
  Future<Map<String, Map<String, dynamic>>> getBatchStudentAttendanceStats(
    List<String> studentIds, [
    String? schoolYear,
  ]) async {
    final Map<String, Map<String, dynamic>> out = {};
    if (studentIds.isEmpty) return out;
    final year = schoolYear ?? await getActiveSchoolYear();

    final results = await Supabase.instance.client
        .from('attendance')
        .select('student_id, status')
        .inFilter('student_id', studentIds)
        .eq('school_year', year);

    final Map<String, Map<String, int>> counts = {};
    for (final r in results) {
      final sid = r['student_id']?.toString() ?? '';
      if (sid.isEmpty) continue;
      final c = counts.putIfAbsent(sid, () => {'total': 0, 'present': 0, 'late': 0, 'absent': 0});
      c['total'] = c['total']! + 1;
      final status = r['status'];
      if (status == 'Present') c['present'] = c['present']! + 1;
      else if (status == 'Late') c['late'] = c['late']! + 1;
      else if (status == 'Absent') c['absent'] = c['absent']! + 1;
    }

    for (final sid in studentIds) {
      final c = counts[sid];
      if (c == null || c['total'] == 0) {
        out[sid] = {'total': 0, 'present': 0, 'late': 0, 'absent': 0, 'percentage': 'No Data'};
      } else {
        final total = c['total']!;
        final present = c['present']!;
        final late = c['late']!;
        final absent = c['absent']!;
        final pct = ((present + late) / total) * 100;
        out[sid] = {
          'total': total,
          'present': present,
          'late': late,
          'absent': absent,
          'percentage': '${pct.toStringAsFixed(1)}%',
          'present_pct': pct,
        };
      }
    }
    return out;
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

  // Get Announcements
  Future<List<Map<String, dynamic>>> getAnnouncements(
    String? username, {
    String? role,
    bool includeArchived = false,
  }) async {
    late final List<dynamic> results;
    if (role == 'student' && username != null) {
      final s = await getStudentByEmail(username);
      if (s != null) {
        final sectionPattern = '${s["grade_level"]} - ${s["section"]}%';
        results = await Supabase.instance.client.from('announcements')
            .select()
            .or('audience.eq.System-wide,audience.eq.All Students,audience.like.$sectionPattern')
            .order('is_pinned', ascending: false)
            .order('id', ascending: false);
      } else {
        results = await Supabase.instance.client.from('announcements')
            .select()
            .or('audience.eq.System-wide,audience.eq.All Students')
            .order('is_pinned', ascending: false)
            .order('id', ascending: false);
      }
    } else if (username != null && role != 'admin') {
      results = await Supabase.instance.client.from('announcements')
          .select()
          .or('author.eq.$username,audience.eq.System-wide,audience.eq.All Teachers')
          .order('is_pinned', ascending: false)
          .order('id', ascending: false);
    } else {
      results = await Supabase.instance.client.from('announcements')
          .select()
          .order('is_pinned', ascending: false)
          .order('id', ascending: false);
    }

    final list = List<Map<String, dynamic>>.from(results);
    final List<dynamic> expiredIds = [];
    for (final a in list) {
      if (shouldAutoArchiveAnnouncement(a)) {
        a['status'] = 'Archived';
        if (a['id'] != null) {
          expiredIds.add(a['id']);
        }
      }
    }

    if (expiredIds.isNotEmpty) {
      try {
        await Supabase.instance.client
            .from('announcements')
            .update({'status': 'Archived'})
            .inFilter('id', expiredIds);
      } catch (e) {
        print('Error auto-archiving expired announcements: $e');
      }
    }

    if (!includeArchived) {
      return list.where((a) => !isAnnouncementArchived(a)).toList();
    }
    return list;
  }

  // Delete Announcement
  Future<void> deleteAnnouncement(int id) async {
    await Supabase.instance.client.from('announcements').delete().eq('id', id);
  }

  // Update Announcement
  Future<void> updateAnnouncement(int id, Map<String, dynamic> announcementData) async {
    await Supabase.instance.client.from('announcements').update(announcementData).eq('id', id);
  }

  // Archive Announcement (unpins so it does not remain pinned in archive)
  Future<void> archiveAnnouncement(int id) async {
    await Supabase.instance.client
        .from('announcements')
        .update({'status': 'Archived', 'is_pinned': 0})
        .eq('id', id);
  }

  // Restore Archived Announcement (refreshes date_posted so it stays active for another 30 days)
  Future<void> restoreAnnouncement(int id) async {
    final today = DateTime.now().toString().split(' ')[0];
    await Supabase.instance.client
        .from('announcements')
        .update({'status': 'Active', 'date_posted': today})
        .eq('id', id);
  }

  // --- NOTIFICATIONS --- //
  Future<int> insertNotification(Map<String, dynamic> notification) async {
    await Supabase.instance.client.from('notifications').insert(notification);
    return 1;
  }

  Future<void> insertNotificationsBatch(List<Map<String, dynamic>> notifications) async {
    if (notifications.isEmpty) return;
    await Supabase.instance.client.from('notifications').insert(notifications);
  }

  Future<List<Map<String, dynamic>>> getNotificationsForUser(String username) async {
    final results = await Supabase.instance.client.from('notifications')
        .select()
        .eq('receiver_username', username)
        .order('id', ascending: false);
    return List<Map<String, dynamic>>.from(results);
  }

  Future<List<Map<String, dynamic>>> getNotificationsSentBy(String senderUsername) async {
    final results = await Supabase.instance.client.from('notifications')
        .select()
        .eq('sender_username', senderUsername)
        .order('id', ascending: false);
    return List<Map<String, dynamic>>.from(results);
  }

  Future<void> markNotificationAsRead(int id) async {
    await Supabase.instance.client.from('notifications').update({'status': 'Read'}).eq('id', id);
  }

  Future<void> markAllNotificationsAsRead(String username) async {
    await Supabase.instance.client
        .from('notifications')
        .update({'status': 'Read'})
        .eq('receiver_username', username)
        .neq('status', 'Read');
  }

  // ── Audit Logs (Immutable Activity Trail) ─────────────────────────────────

  Future<void> logAuditEvent({
    required String action,
    required String targetType,
    String? targetId,
    String? details,
    String? actorEmail,
  }) async {
    try {
      final client = _tryGetSupabaseClient();
      if (client == null) return;
      final email = (actorEmail?.trim().isNotEmpty == true)
          ? actorEmail!.trim()
          : (client.auth.currentUser?.email ?? 'system');

      String role = '';
      if (email != 'system') {
        try {
          final row = await client
              .from('users')
              .select('role')
              .ilike('username', email)
              .limit(1)
              .maybeSingle();
          role = row?['role']?.toString() ?? '';
        } catch (_) {}
      }

      await client.from('audit_logs').insert({
        'actor_email': email,
        'actor_role': role,
        'action': action,
        'target_type': targetType,
        'target_id': targetId,
        'details': details,
      });
    } catch (e) {
      // Never block primary user flow if audit_logs table is not yet created.
      print('Audit log skipped ($action): $e');
    }
  }

  Future<List<Map<String, dynamic>>> getAuditLogs({
    int limit = 200,
    String? actionFilter,
  }) async {
    var query = Supabase.instance.client.from('audit_logs').select();
    if (actionFilter != null && actionFilter.isNotEmpty && actionFilter != 'All') {
      query = query.ilike('action', '%$actionFilter%');
    }
    final results = await query.order('created_at', ascending: false).limit(limit);
    return List<Map<String, dynamic>>.from(results);
  }

  // ── AI Intervention Plans (Persistent Tracking) ───────────────────────────

  Future<int?> saveInterventionPlan({
    required String studentId,
    required String studentEmail,
    required String studentName,
    required String parentEmail,
    required String schoolYear,
    required String gradingPeriod,
    required String riskLevel,
    required String planText,
  }) async {
    try {
      final res = await Supabase.instance.client
          .from('intervention_plans')
          .insert({
            'student_id': studentId,
            'student_email': studentEmail,
            'student_name': studentName,
            'parent_email': parentEmail,
            'school_year': schoolYear,
            'grading_period': gradingPeriod,
            'risk_level': riskLevel,
            'plan_text': planText,
            'status': 'Pending',
          })
          .select('id')
          .single();
      return (res['id'] as num?)?.toInt();
    } catch (e) {
      print('Note: intervention_plans insert skipped: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> getLatestInterventionPlan({
    required String studentEmail,
    required String schoolYear,
    required String gradingPeriod,
  }) async {
    try {
      final results = await Supabase.instance.client
          .from('intervention_plans')
          .select()
          .eq('student_email', studentEmail)
          .eq('school_year', schoolYear)
          .eq('grading_period', gradingPeriod)
          .order('created_at', ascending: false)
          .limit(1);
      if (results.isNotEmpty) {
        return Map<String, dynamic>.from(results.first);
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  Future<bool> updateInterventionPlanStatus(int id, String status) async {
    try {
      await Supabase.instance.client.from('intervention_plans').update({
        'status': status,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        if (status == 'Acknowledged')
          'acknowledged_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', id);
      return true;
    } catch (e) {
      print('Note: intervention_plans status update skipped: $e');
      return false;
    }
  }

  // --- Remarks Methods ---
  Future<void> saveStudentRemark(String studentId, String subjectCode, String gradingPeriod, String remark) async {
    final existing = await Supabase.instance.client.from('student_remarks')
        .select()
        .eq('student_id', studentId)
        .eq('subject_code', subjectCode)
        .eq('grading_period', gradingPeriod)
        .limit(1);

    if (existing.isNotEmpty) {
      await Supabase.instance.client.from('student_remarks').update({
        'remark': remark,
        'created_at': DateTime.now().toIso8601String(),
      }).eq('id', existing.first['id']);
    } else {
      await Supabase.instance.client.from('student_remarks').insert({
        'student_id': studentId,
        'subject_code': subjectCode,
        'grading_period': gradingPeriod,
        'remark': remark,
        'created_at': DateTime.now().toIso8601String(),
      });
    }
  }

  Future<String?> getStudentRemark(String studentId, String subjectCode, String gradingPeriod) async {
    final results = await Supabase.instance.client.from('student_remarks')
        .select()
        .eq('student_id', studentId)
        .eq('subject_code', subjectCode)
        .eq('grading_period', gradingPeriod)
        .limit(1);
    if (results.isNotEmpty) return results.first['remark']?.toString();
    return null;
  }

  Future<List<Map<String, dynamic>>> getStudentAllRemarksByEmail(String email) async {
    final student = await getStudentByEmail(email);
    if (student == null) return [];
    
    final results = await Supabase.instance.client.from('student_remarks')
        .select()
        .eq('student_id', student['student_id'].toString());
    return List<Map<String, dynamic>>.from(results);
  }

  // Update FCM Token for user
  Future<void> updateUserFCMToken(String username, String token) async {
    try {
      await Supabase.instance.client
          .from('users')
          .update({'fcm_token': token})
          .eq('username', username);
    } catch (e) {
      print('Error updating FCM token: $e');
    }
  }
  // --- SCHOOL YEAR MANAGEMENT ---
  Future<String> getActiveSchoolYear({bool forceRefresh = false}) async {
    if (!forceRefresh && _activeSchoolYearCache != null && !_activeSchoolYearCache!.isExpired) {
      return _activeSchoolYearCache!.value;
    }
    try {
      final results = await Supabase.instance.client.from('school_years')
          .select('year_label')
          .eq('is_active', true)
          .limit(1);
      if (results.isNotEmpty) {
        final year = results.first['year_label'].toString();
        _activeSchoolYearCache = _TimedCacheEntry(year, DateTime.now().add(_schoolYearCacheTtl));
        return year;
      }
    } catch (e) {
      print('Error getting active school year: $e');
    }
    return 'S.Y. 2025-2026'; // Fallback
  }

  Future<List<String>> getAllSchoolYears({bool forceRefresh = false}) async {
    if (!forceRefresh && _allSchoolYearsCache != null && !_allSchoolYearsCache!.isExpired) {
      return List<String>.from(_allSchoolYearsCache!.value);
    }
    try {
      final results = await Supabase.instance.client.from('school_years')
          .select('year_label')
          .order('id', ascending: false);
      final years = results.map((e) => e['year_label'].toString()).toList();
      _allSchoolYearsCache = _TimedCacheEntry(years, DateTime.now().add(_schoolYearCacheTtl));
      return List<String>.from(years);
    } catch (e) {
      print('Error getting all school years: $e');
      return ['S.Y. 2025-2026'];
    }
  }

  Future<void> addSchoolYear(String yearLabel) async {
    await Supabase.instance.client.from('school_years').insert({
      'year_label': yearLabel,
      'is_active': false,
    });
    _allSchoolYearsCache = null;
  }

  Future<void> setActiveSchoolYear(String yearLabel) async {
    // Set all to false
    await Supabase.instance.client.from('school_years').update({'is_active': false}).neq('id', 0);
    // Set specific to true
    await Supabase.instance.client.from('school_years').update({'is_active': true}).eq('year_label', yearLabel);
    _activeSchoolYearCache = _TimedCacheEntry(yearLabel, DateTime.now().add(_schoolYearCacheTtl));
    _allSchoolYearsCache = null;
  }

  // --- ENROLLMENT & YEAR-END ROLLOVER ---

  // JHS Grade Level progression map
  static const Map<String, String> _jhsNextGrade = {
    'Grade 7': 'Grade 8',
    'Grade 8': 'Grade 9',
    'Grade 9': 'Grade 10',
    'Grade 10': 'Grade 10', // Will be Graduated
  };

  /// Determine promotion status from average final grade across all subjects.
  /// Returns: 'Promoted', 'Retained', 'Conditional', 'Graduated'
  String _computePromotionStatus(String gradeLevel, double avgGrade, int failedSubjects) {
    if (gradeLevel == 'Grade 10') {
      // JHS Graduation
      if (failedSubjects == 0) return 'Graduated';
      if (failedSubjects <= 2) return 'Conditional';
      return 'Retained';
    }
    if (failedSubjects == 0) return 'Promoted';
    if (failedSubjects <= 2) return 'Conditional';
    return 'Retained';
  }

  /// Preview rollover — returns a list of student promotion previews
  /// without actually making any changes (bulk fetches scores in one pass).
  Future<List<Map<String, dynamic>>> previewRollover() async {
    final activeYear = await getActiveSchoolYear();

    final results = await Future.wait([
      Supabase.instance.client
          .from('students')
          .select()
          .eq('is_active', 1)
          .inFilter('enrollment_status', ['Enrolled', 'Not Enrolled'])
          .order('grade_level', ascending: true),
      Supabase.instance.client
          .from('scores')
          .select('student_id, subject_code, score, total_score')
          .eq('school_year', activeYear),
    ]);

    final students = List<Map<String, dynamic>>.from(results[0] as List);
    final allScores = List<Map<String, dynamic>>.from(results[1] as List);

    // Group scores by student_id -> subject_code in memory
    final Map<String, Map<String, List<Map<String, dynamic>>>> scoresByStudentSubject = {};
    for (final s in allScores) {
      final sid = s['student_id']?.toString() ?? '';
      final subj = s['subject_code']?.toString() ?? '';
      if (sid.isEmpty || subj.isEmpty) continue;
      scoresByStudentSubject
          .putIfAbsent(sid, () => {})
          .putIfAbsent(subj, () => [])
          .add(s);
    }

    final List<Map<String, dynamic>> previews = [];

    for (final student in students) {
      final studentId = student['student_id']?.toString() ?? '';
      final gradeLevel = student['grade_level']?.toString() ?? '';
      final bySubject = scoresByStudentSubject[studentId] ?? const {};

      double totalAvg = 0;
      int subjectCount = 0;
      int failedSubjects = 0;

      for (final subjectScores in bySubject.values) {
        if (subjectScores.isEmpty) continue;
        double totalScore = 0, maxScore = 0;
        for (final s in subjectScores) {
          totalScore += (s['score'] as num?)?.toDouble() ?? 0;
          maxScore += (s['total_score'] as num?)?.toDouble() ?? 0;
        }
        final pct = maxScore > 0 ? (totalScore / maxScore) * 100 : 0.0;
        final transmuted = transmuteGrade(pct);
        if (transmuted < 75) failedSubjects++;
        totalAvg += transmuted;
        subjectCount++;
      }

      final avg = subjectCount > 0 ? totalAvg / subjectCount : 0.0;
      final promotionStatus = _computePromotionStatus(gradeLevel, avg, failedSubjects);
      final nextGrade = (promotionStatus == 'Retained')
          ? gradeLevel
          : _jhsNextGrade[gradeLevel] ?? gradeLevel;

      previews.add({
        'student_id': studentId,
        'name': student['name'],
        'grade_level': gradeLevel,
        'section': student['section'],
        'average_grade': avg,
        'failed_subjects': failedSubjects,
        'promotion_status': promotionStatus,
        'next_grade_level': nextGrade,
        'has_scores': subjectCount > 0,
      });
    }

    return previews;
  }

  /// Perform the actual End of School Year rollover.
  /// Creates new school year, updates grade levels concurrently in batches, sets enrollment to Not Enrolled.
  Future<void> performYearEndRollover({
    required String newSchoolYear,
    required List<Map<String, dynamic>> previewData,
  }) async {
    // 1. Create and activate the new school year
    await addSchoolYear(newSchoolYear);
    await setActiveSchoolYear(newSchoolYear);

    // 2. Process students concurrently in bounded batches to avoid connection spikes
    const int batchSize = 20;
    for (int i = 0; i < previewData.length; i += batchSize) {
      final chunk = previewData.sublist(
        i,
        (i + batchSize > previewData.length) ? previewData.length : i + batchSize,
      );
      await Future.wait(chunk.map((preview) {
        final studentId = preview['student_id'];
        final promotionStatus = preview['promotion_status'];
        final nextGrade = preview['next_grade_level'];

        final updateData = <String, dynamic>{
          'promotion_status': promotionStatus,
          'section': '', // Clear section for all
        };

        if (promotionStatus == 'Graduated') {
          updateData['enrollment_status'] = 'Graduated';
        } else {
          updateData['grade_level'] = nextGrade;
          updateData['enrollment_status'] = 'Not Enrolled';
        }

        return Supabase.instance.client
            .from('students')
            .update(updateData)
            .eq('student_id', studentId);
      }));
    }
    invalidateStudentCache();
    await logAuditEvent(
      action: 'SCHOOL_YEAR_ROLLOVER',
      targetType: 'school_years',
      targetId: newSchoolYear,
      details: 'Executed year-end rollover into $newSchoolYear',
    );
  }

  /// Enroll a student (set enrollment_status = 'Enrolled')
  Future<void> enrollStudent(String studentId, {String? section}) async {
    final updateData = <String, dynamic>{'enrollment_status': 'Enrolled'};
    if (section != null && section.isNotEmpty) {
      updateData['section'] = section;
    }
    await Supabase.instance.client
        .from('students')
        .update(updateData)
        .eq('student_id', studentId);
  }

  /// Update enrollment status (Enrolled / Not Enrolled / Transferred Out / Dropped)
  Future<void> updateEnrollmentStatus(String studentId, String status) async {
    await Supabase.instance.client
        .from('students')
        .update({'enrollment_status': status})
        .eq('student_id', studentId);
  }

  /// Get students filtered by enrollment status
  Future<List<Map<String, dynamic>>> getStudentsByEnrollmentStatus(String status) async {
    if (status == 'All') {
      final results = await Supabase.instance.client
          .from('students')
          .select()
          .eq('is_active', 1)
          .order('name', ascending: true);
      return List<Map<String, dynamic>>.from(results);
    }
    final results = await Supabase.instance.client
        .from('students')
        .select()
        .eq('is_active', 1)
        .eq('enrollment_status', status)
        .order('name', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // --- GRADING SYSTEM (New DepEd DO 015 s. 2026 Transmutation & ECR Auto-Detection) ---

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

  /// Save detected transmutation table for a class / subject (persists locally and to Supabase)
  Future<void> saveTransmutationTable(String subjectCode, String section, EcrTransmutationTable table) async {
    final exactKey = _normalizeTransKey(subjectCode, section);
    final subjectKey = _normalizeTransKey(subjectCode);

    _transmutationCache[exactKey] = table;
    _transmutationCache[subjectKey] = table;
    _missingTransmutationKeys.remove(exactKey);
    _missingTransmutationKeys.remove(subjectKey);

    final jsonStr = jsonEncode(table.toJson());

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('ecr_transmutation_$exactKey', jsonStr);
      await prefs.setString('ecr_transmutation_$subjectKey', jsonStr);
    } catch (e) {
      print('Note: saving transmutation table locally: $e');
    }

    final client = _tryGetSupabaseClient();
    if (client != null) {
      try {
        final now = DateTime.now().toIso8601String();
        final rows = <Map<String, dynamic>>[
          {
            'lookup_key': exactKey,
            'subject_code': subjectCode.trim(),
            'section_name': section.trim(),
            'table_json': jsonStr,
            'updated_at': now,
          },
        ];
        if (subjectKey != exactKey) {
          rows.add({
            'lookup_key': subjectKey,
            'subject_code': subjectCode.trim(),
            'section_name': '',
            'table_json': jsonStr,
            'updated_at': now,
          });
        }
        await client
            .from('ecr_transmutation_tables')
            .upsert(rows, onConflict: 'lookup_key');
      } catch (e) {
        print('Note: ecr_transmutation_tables sync skipped: $e');
      }
    }
  }

  /// Retrieve detected transmutation table for a class / subject (never leaks across unrelated subjects)
  Future<EcrTransmutationTable?> getTransmutationTable(String subjectCode, [String? section]) async {
    final exactKey = _normalizeTransKey(subjectCode, section);
    final subjectKey = _normalizeTransKey(subjectCode);

    if (_transmutationCache.containsKey(exactKey)) {
      return _transmutationCache[exactKey];
    }
    if (_transmutationCache.containsKey(subjectKey)) {
      return _transmutationCache[subjectKey];
    }

    final client = _tryGetSupabaseClient();
    final missingUntil = _missingTransmutationKeys[exactKey];
    final isNegativelyCached = missingUntil != null && DateTime.now().isBefore(missingUntil);

    if (client != null && !isNegativelyCached) {
      try {
        final keys = exactKey == subjectKey ? [exactKey] : [exactKey, subjectKey];
        final results = await client
            .from('ecr_transmutation_tables')
            .select('lookup_key, table_json')
            .inFilter('lookup_key', keys);

        if (results.isNotEmpty) {
          Map<String, dynamic>? matchedRow;
          for (final row in results) {
            if (row['lookup_key']?.toString() == exactKey) {
              matchedRow = Map<String, dynamic>.from(row);
              break;
            }
          }
          matchedRow ??= Map<String, dynamic>.from(results.first);

          final rawJson = matchedRow['table_json'];
          Map<String, dynamic>? decoded;
          if (rawJson is String && rawJson.isNotEmpty) {
            final parsed = jsonDecode(rawJson);
            if (parsed is Map<String, dynamic>) decoded = parsed;
          } else if (rawJson is Map) {
            decoded = Map<String, dynamic>.from(rawJson);
          }

          if (decoded != null) {
            final table = EcrTransmutationTable.fromJson(decoded);
            final matchedKey = matchedRow['lookup_key']?.toString() ?? exactKey;
            _transmutationCache[matchedKey] = table;
            _transmutationCache[exactKey] = table;
            _missingTransmutationKeys.remove(exactKey);
            try {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString('ecr_transmutation_$matchedKey', jsonEncode(table.toJson()));
            } catch (_) {}
            return table;
          }
        } else {
          _missingTransmutationKeys[exactKey] = DateTime.now().add(const Duration(seconds: 60));
        }
      } catch (e) {
        print('Note: ecr_transmutation_tables query skipped: $e');
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final exactRaw = prefs.getString('ecr_transmutation_$exactKey');
      final raw = exactRaw ?? prefs.getString('ecr_transmutation_$subjectKey');

      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final table = EcrTransmutationTable.fromJson(decoded);
          if (exactRaw != null) {
            _transmutationCache[exactKey] = table;
          } else {
            _transmutationCache[subjectKey] = table;
          }
          return table;
        }
      }
    } catch (_) {}

    return null;
  }

  /// Synchronously get cached transmutation table if already loaded in memory
  EcrTransmutationTable? getCachedTransmutationTable(String subjectCode, [String? section]) {
    final exactKey = _normalizeTransKey(subjectCode, section);
    final subjectKey = _normalizeTransKey(subjectCode);
    return _transmutationCache[exactKey] ?? _transmutationCache[subjectKey];
  }

  // Base-70 Transmutation: Raw score of 70 = 75.
  // Dynamic: adapts automatically to custom ECR transmutation table or passing threshold if detected.
  double transmuteGrade(
    double initialGrade, {
    EcrTransmutationTable? customTable,
    double? passingRawThreshold,
  }) {
    // 1. If explicit or active custom table is detected, use exact lookup
    final activeTable = customTable ?? _activeTransmutationTable;
    if (activeTable != null && activeTable.isDetected && activeTable.brackets.isNotEmpty) {
      return activeTable.lookup(initialGrade).toDouble();
    }

    // 2. Dynamic passing raw threshold if customized
    final passingRaw = passingRawThreshold ?? activeTable?.passingRawScore ?? 70.0;

    if (initialGrade >= 100) return 100.0;
    if (initialGrade <= 0) return 60.0;

    double transmuted;
    if (initialGrade >= passingRaw) {
      // Passing: passingRaw to 100 maps to 75 to 100
      transmuted = 75 + ((initialGrade - passingRaw) / (100.0 - passingRaw)) * 25;
      return transmuted.roundToDouble();
    } else {
      // Failing: 0 to (passingRaw - 0.01) maps to 60 to 74
      transmuted = 60 + (initialGrade / passingRaw) * 15;
      double rounded = transmuted.roundToDouble();
      // Ensure a failing raw score does not round up to a passing 75
      return rounded >= 75 ? 74.0 : rounded;
    }
  }

  // --- ECR Import & Mapping Template Helpers ---

  /// Save or update column mapping template for teacher + subject
  Future<void> saveMappingTemplate({
    required String teacherId,
    required String subjectId,
    required Map<String, String> mappingJson,
  }) async {
    try {
      final existing = await Supabase.instance.client
          .from('column_mapping_templates')
          .select()
          .eq('teacher_id', teacherId)
          .eq('subject_id', subjectId)
          .limit(1);

      final payload = {
        'teacher_id': teacherId,
        'subject_id': subjectId,
        'mapping_json': jsonEncode(mappingJson),
        'updated_at': DateTime.now().toIso8601String(),
      };

      if (existing.isNotEmpty) {
        await Supabase.instance.client
            .from('column_mapping_templates')
            .update(payload)
            .eq('id', existing.first['id']);
      } else {
        await Supabase.instance.client
            .from('column_mapping_templates')
            .insert(payload);
      }
    } catch (e) {
      print('Note: column_mapping_templates table missing or error saving: $e');
    }
  }

  /// Get column mapping template for teacher + subject
  Future<Map<String, String>?> getMappingTemplate({
    required String teacherId,
    required String subjectId,
  }) async {
    try {
      final results = await Supabase.instance.client
          .from('column_mapping_templates')
          .select()
          .eq('teacher_id', teacherId)
          .eq('subject_id', subjectId)
          .limit(1);

      if (results.isNotEmpty) {
        final raw = results.first['mapping_json'];
        if (raw is String) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
          }
        } else if (raw is Map) {
          return raw.map((k, v) => MapEntry(k.toString(), v.toString()));
        }
      }
    } catch (e) {
      print('Note: column_mapping_templates query error: $e');
    }
    return null;
  }

  /// Save or update scores in batch with in-memory key reconciliation and chunked writes.
  /// Zero-migration compatible: reconciles existing record IDs and splits into chunked update/insert calls.
  /// When [pruneUnmatchedForClass] is true, deletes stale scores for the target class/period/year
  /// only after all incoming chunks save without error.
  Future<int> batchSaveScores(
    List<Map<String, dynamic>> scoreList, {
    bool pruneUnmatchedForClass = false,
  }) async {
    if (scoreList.isEmpty) return 0;

    // 1. Identify distinct classes/periods to reconcile existing records
    final first = scoreList.first;
    final subjectCode = first['subject_code']?.toString() ?? '';
    final sectionName = first['section_name']?.toString() ?? '';
    final gradeLevel = first['grade_level']?.toString() ?? '';
    final gradingPeriod = first['grading_period']?.toString() ?? '';
    final schoolYear = first['school_year']?.toString();
    final hasSchoolYear = schoolYear != null && schoolYear.trim().isNotEmpty;

    // 2. Paginated SELECT of existing scores past PostgREST's 1,000-row default
    Future<List<Map<String, dynamic>>> fetchExisting({required bool filterBySchoolYear}) async {
      final List<Map<String, dynamic>> results = [];
      const int pageSize = 1000;
      int page = 0;
      bool hasMore = true;
      final aliases = getPeriodAliases(gradingPeriod);

      while (hasMore) {
        var query = Supabase.instance.client
            .from('scores')
            .select('id, student_id, subject_code, category, item_label, grading_period, school_year')
            .eq('subject_code', subjectCode)
            .eq('section_name', sectionName)
            .inFilter('grading_period', aliases);

        if (gradeLevel.isNotEmpty) {
          query = query.eq('grade_level', gradeLevel);
        }
        if (filterBySchoolYear && hasSchoolYear) {
          query = query.eq('school_year', schoolYear.trim());
        }

        final pageResults = await query.range(page * pageSize, (page + 1) * pageSize - 1);
        final list = List<Map<String, dynamic>>.from(pageResults);
        results.addAll(list);

        if (list.length < pageSize) {
          hasMore = false;
        } else {
          page++;
        }
      }
      return results;
    }

    List<Map<String, dynamic>> existingScores = [];
    try {
      existingScores = await fetchExisting(filterBySchoolYear: hasSchoolYear);
    } catch (e) {
      if (hasSchoolYear && e.toString().toLowerCase().contains('school_year')) {
        try {
          existingScores = await fetchExisting(filterBySchoolYear: false);
        } catch (fallbackErr) {
          print('Note: Paginated reconciliation query fallback returned: $fallbackErr');
        }
      } else {
        print('Note: Paginated reconciliation query returned: $e');
      }
    }

    // 3. Build in-memory lookup index by composite key (preserving duplicate IDs for cleanup if any)
    final Map<String, dynamic> existingKeyMap = {};
    final List<dynamic> duplicateExistingIds = [];
    for (final row in existingScores) {
      final key = buildScoreCompositeKey(
        studentId: row['student_id']?.toString() ?? '',
        subjectCode: row['subject_code']?.toString() ?? '',
        category: row['category']?.toString() ?? '',
        itemLabel: row['item_label']?.toString() ?? '',
        gradingPeriod: row['grading_period']?.toString() ?? '',
        schoolYear: row['school_year']?.toString(),
      );
      if (existingKeyMap.containsKey(key)) {
        if (row['id'] != null) duplicateExistingIds.add(row['id']);
      } else {
        existingKeyMap[key] = row['id'];
      }
    }

    // 4. Deduplicate incoming scores by composite key, keeping last occurrence
    final Map<String, Map<String, dynamic>> deduplicatedByKey = {};
    for (final score in scoreList) {
      final key = buildScoreCompositeKey(
        studentId: score['student_id']?.toString() ?? '',
        subjectCode: score['subject_code']?.toString() ?? '',
        category: score['category']?.toString() ?? '',
        itemLabel: score['item_label']?.toString() ?? '',
        gradingPeriod: score['grading_period']?.toString() ?? '',
        schoolYear: score['school_year']?.toString(),
      );
      deduplicatedByKey[key] = score;
    }

    // 5. Split incoming scores into updates (matching id) and inserts (new records)
    List<Map<String, dynamic>> toUpdate = [];
    List<Map<String, dynamic>> toInsert = [];

    for (final entry in deduplicatedByKey.entries) {
      final copy = Map<String, dynamic>.from(entry.value);
      if (existingKeyMap.containsKey(entry.key)) {
        copy['id'] = existingKeyMap[entry.key];
        toUpdate.add(copy);
      } else {
        toInsert.add(copy);
      }
    }

    int savedCount = 0;
    bool hadWriteError = false;
    const int chunkSize = 150;

    // 6. Process updates in chunks
    for (int i = 0; i < toUpdate.length; i += chunkSize) {
      final chunk = toUpdate.sublist(i, (i + chunkSize > toUpdate.length) ? toUpdate.length : i + chunkSize);
      try {
        await Supabase.instance.client.from('scores').upsert(chunk);
        savedCount += chunk.length;
      } catch (e) {
        // Fallback row-by-row on error
        for (final row in chunk) {
          try {
            await Supabase.instance.client.from('scores').update(row).eq('id', row['id']);
            savedCount++;
          } catch (_) {
            hadWriteError = true;
          }
        }
      }
    }

    // 7. Process inserts in chunks
    for (int i = 0; i < toInsert.length; i += chunkSize) {
      final chunk = toInsert.sublist(i, (i + chunkSize > toInsert.length) ? toInsert.length : i + chunkSize);
      try {
        await Supabase.instance.client.from('scores').insert(chunk);
        savedCount += chunk.length;
      } catch (e) {
        for (final row in chunk) {
          try {
            await Supabase.instance.client.from('scores').insert(row);
            savedCount++;
          } catch (_) {
            hadWriteError = true;
          }
        }
      }
    }

    // 8. Prune stale scores for this class/period/year only if all incoming saves succeeded
    if (pruneUnmatchedForClass && !hadWriteError && savedCount == deduplicatedByKey.length) {
      final Set<String> incomingKeys = deduplicatedByKey.keys.toSet();
      final List<dynamic> staleIds = [...duplicateExistingIds];
      for (final entry in existingKeyMap.entries) {
        if (!incomingKeys.contains(entry.key) && entry.value != null) {
          staleIds.add(entry.value);
        }
      }

      for (int i = 0; i < staleIds.length; i += chunkSize) {
        final idChunk = staleIds.sublist(i, (i + chunkSize > staleIds.length) ? staleIds.length : i + chunkSize);
        try {
          await Supabase.instance.client
              .from('scores')
              .delete()
              .inFilter('id', idChunk);
        } catch (e) {
          print('Note: pruning stale scores chunk error: $e');
        }
      }
    }

    if (savedCount > 0 && scoreList.isNotEmpty) {
      await logAuditEvent(
        action: 'SCORE_ENCODED',
        targetType: 'scores',
        targetId: '$subjectCode - $sectionName ($gradingPeriod)',
        details: 'Saved $savedCount score record(s)',
      );
    }

    return savedCount;
  }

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

  Future<Map<String, dynamic>> getGradeBreakdown({
    required String studentId,
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String gradingPeriod,
    required String schoolYear,
  }) async {
    final setup = await getAssessmentSetup(
      subjectCode: subjectCode,
      sectionName: sectionName,
      gradeLevel: gradeLevel,
      gradingPeriod: gradingPeriod,
    );
    final transTable = await getTransmutationTable(subjectCode, sectionName);

    final aliases = getPeriodAliases(gradingPeriod);
    List<Map<String, dynamic>> scores = [];
    try {
      var query = Supabase.instance.client
          .from('scores')
          .select()
          .eq('student_id', studentId)
          .eq('subject_code', subjectCode)
          .inFilter('grading_period', aliases);

      if (schoolYear.isNotEmpty) {
        query = query.eq('school_year', schoolYear);
      }
      final res = await query;
      scores = List<Map<String, dynamic>>.from(res);
    } catch (_) {
      try {
        final res = await Supabase.instance.client
            .from('scores')
            .select()
            .eq('student_id', studentId)
            .eq('subject_code', subjectCode)
            .inFilter('grading_period', aliases);
        scores = List<Map<String, dynamic>>.from(res);
      } catch (_) {}
    }

    List<String> parseLabels(dynamic data, int fallbackCount, String prefix) {
      if (data != null && data is String) {
        try {
          final decoded = jsonDecode(data);
          if (decoded is List && decoded.isNotEmpty) {
            return decoded.map((e) => e.toString()).toList();
          }
        } catch (_) {}
      } else if (data is List && data.isNotEmpty) {
        return data.map((e) => e.toString()).toList();
      }
      return fallbackCount > 0 ? List.generate(fallbackCount, (i) => '$prefix ${i + 1}') : ['$prefix 1'];
    }

    List<Map<String, dynamic>> validScores = List.from(scores);

    if (setup != null) {
      final wwItems = (setup['ww_items'] as num?)?.toInt() ?? 10;
      final ptItems = (setup['pt_items'] as num?)?.toInt() ?? 10;
      final teItems = (setup['te_items'] as num?)?.toInt() ?? 1;

      final wwLabels = parseLabels(setup['ww_labels'], wwItems, 'Written Works');
      final ptLabels = parseLabels(setup['pt_labels'], ptItems, 'Performance Tasks');
      final teLabels = parseLabels(setup['te_labels'], teItems, 'Term Exams');
      
      validScores = validScores.where((s) {
        final cat = s['category']?.toString().toLowerCase() ?? '';
        final label = s['item_label']?.toString() ?? '';
        final itemNum = int.tryParse(label.replaceAll(RegExp(r'[^0-9]'), ''));
        
        if (cat.contains('written') || cat == 'ww') {
          return wwLabels.contains(label) || (itemNum != null && itemNum <= wwItems);
        }
        if (cat.contains('performance') || cat == 'pt') {
          return ptLabels.contains(label) || (itemNum != null && itemNum <= ptItems);
        }
        if (cat.contains('exam') || cat.contains('test') || cat.contains('quarterly') || cat == 'qa') {
          return teLabels.contains(label) || (itemNum != null && itemNum <= teItems);
        }
        return false;
      }).toList();
    }

    // If no setup, compute raw average
    if (setup == null) {
      double total = 0, max = 0;
      for (final r in validScores) {
        total += (r['score'] as num?)?.toDouble() ?? 0;
        max += (r['total_score'] as num?)?.toDouble() ?? 0;
      }
      double initial = max > 0 ? (total / max) * 100 : 0.0;
      double finalGrade = transmuteGrade(initial, customTable: transTable);
      return {
        'hasSetup': false,
        'initialGrade': initial,
        'finalGrade': finalGrade,
        'hasScores': max > 0,
        'rawScores': validScores,
      };
    }

    // With setup, compute breakdown
    double wWW = (setup['ww_weight'] as num?)?.toDouble() ?? 0.0;
    double wPT = (setup['pt_weight'] as num?)?.toDouble() ?? 0.0;
    double wTE = (setup['te_weight'] as num?)?.toDouble() ?? 0.0;

    Map<String, dynamic> computeCat(String cat, double weight) {
      final catLower = cat.toLowerCase();
      var filtered = validScores.where((s) {
        final c = s['category']?.toString().toLowerCase() ?? '';
        if (catLower.contains('written')) return c.contains('written') || c == 'ww';
        if (catLower.contains('performance')) return c.contains('performance') || c == 'pt';
        if (catLower.contains('exam')) return c.contains('exam') || c.contains('test') || c.contains('quarterly') || c == 'qa';
        return c == catLower;
      }).toList();

      double t = 0, m = 0;
      for (var s in filtered) {
        t += (s['score'] as num?)?.toDouble() ?? 0;
        m += (s['total_score'] as num?)?.toDouble() ?? 0;
      }
      final bool hasScores = filtered.isNotEmpty && m > 0;
      double avg = hasScores ? (t / m) * 100 : 0.0;
      double earned = avg * (weight / 100);
      return {
        'weight': weight,
        'average': avg,
        'earned': earned,
        'scores': filtered,
        'hasScores': hasScores,
        'totalEarnedScore': t,
        'totalMaxScore': m,
      };
    }

    final wwData = computeCat('Written Works', wWW);
    final ptData = computeCat('Performance Tasks', wPT);
    final teData = computeCat('Term Exams', wTE);

    double totalEarned = (wwData['earned'] as double) +
        (ptData['earned'] as double) +
        (teData['earned'] as double);

    double totalWeight = 0;
    if (wwData['hasScores'] == true) totalWeight += wWW / 100;
    if (ptData['hasScores'] == true) totalWeight += wPT / 100;
    if (teData['hasScores'] == true) totalWeight += wTE / 100;

    double initialGrade = totalWeight > 0 ? totalEarned / totalWeight : 0.0;
    double finalGrade = totalWeight > 0 ? transmuteGrade(initialGrade, customTable: transTable) : 0.0;

    return {
      'hasSetup': true,
      'initialGrade': initialGrade,
      'finalGrade': finalGrade,
      'hasScores': totalWeight > 0,
      'transmutationScale': transTable?.description ?? 'DepEd Base-70',
      'components': {
        'Written Works': wwData,
        'Performance Tasks': ptData,
        'Term Exams': teData,
      },
      'rawScores': validScores,
    };
  }

  // Update student NFC UID
  Future<void> updateStudentNfcUid(String studentId, String uid) async {
    await Supabase.instance.client
        .from('students')
        .update({'nfc_uid': uid})
        .eq('student_id', studentId);
  }

  // Send push notification for attendance
  Future<void> sendAttendanceNotification(String studentId, String studentName, String className, String status) async {
    try {
      // 1. Get student to find parent email
      final studentRes = await Supabase.instance.client.from('students').select('parent_email').eq('student_id', studentId).maybeSingle();
      if (studentRes == null || studentRes['parent_email'] == null) return;
      final parentEmail = studentRes['parent_email'].toString().trim();
      if (parentEmail.isEmpty) return;

      // 2. Get parent FCM token (optional — still save in-app notification if absent)
      String fcmToken = '';
      try {
        final userRes = await Supabase.instance.client.from('users').select('fcm_token').eq('username', parentEmail).maybeSingle();
        fcmToken = userRes?['fcm_token']?.toString().trim() ?? '';
      } catch (_) {}

      // 3. Send Notification via Edge Function
      String message = status == 'Absent'
          ? "Si $studentName ay namarkahang Absent sa klase ng $className ngayong araw."
          : "Si $studentName ay pumasok sa klase ($className) at namarkahang $status ngayong araw.";

      if (fcmToken.isNotEmpty) {
        try {
          await Supabase.instance.client.functions.invoke('send-fcm', body: {
            'token': fcmToken,
            'title': 'Attendance Update',
            'body': message,
            'data': {'route': 'notifications'}
          });
        } catch (e) {
          print('Error sending attendance push: $e');
        }
      }

      // Also save to notifications table so they see it in-app
      await insertNotification({
        'sender_username': 'System',
        'receiver_username': parentEmail,
        'student_id': int.tryParse(studentId) ?? studentId,
        'title': 'Attendance Update',
        'message': message,
        'date': "${DateTime.now().month}/${DateTime.now().day}/${DateTime.now().year}",
        'status': 'Sent'
      });
      
    } catch (e) {
      print('Error sending attendance notification: $e');
    }
  }
}
