part of '../database_helper.dart';

extension DatabaseHelperStudents on DatabaseHelper {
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
    String? nfcUid,
  }) async {
    final activeYear = await getActiveSchoolYear();
    final trimmedStudentId = studentId.trim();
    final studentDefaultPassword = DatabaseHelper.defaultStudentPassword(trimmedStudentId);
    final normalizedNfcUid = DatabaseHelper.normalizeNfcUid(nfcUid);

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
      if (normalizedNfcUid != null) 'nfc_uid': normalizedNfcUid,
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
    String? nfcUid,
    bool clearNfcUid = false,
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
      if (clearNfcUid)
        'nfc_uid': null
      else if (nfcUid != null)
        'nfc_uid': DatabaseHelper.normalizeNfcUid(nfcUid),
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
          DateTime.now().add(DatabaseHelper._entityCacheTtl),
        );
      }
      return map;
    }
    if (key.isNotEmpty) {
      _studentEmailCache[key] = _TimedCacheEntry(null, DateTime.now().add(DatabaseHelper._entityCacheTtl));
    }
    return null;
  }

  // Get a single student by student_id (dash-insensitive for NEU format)
  Future<Map<String, dynamic>?> getStudentByStudentId(String studentId) async {
    final raw = studentId.trim();
    if (raw.isEmpty) return null;

    // 1. Direct query
    final results = await Supabase.instance.client.from('students').select().eq('student_id', raw).limit(1);
    if (results.isNotEmpty) return results.first;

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
      if (altResults.isNotEmpty) return altResults.first;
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


  // Get a single student by NFC / RFID UID
  Future<Map<String, dynamic>?> getStudentByNfcUid(String nfcUid) async {
    final normalized = DatabaseHelper.normalizeNfcUid(nfcUid);
    if (normalized == null) return null;
    final results = await Supabase.instance.client
        .from('students')
        .select()
        .eq('nfc_uid', normalized)
        .limit(1);
    if (results.isNotEmpty) return Map<String, dynamic>.from(results.first);
    return null;
  }

  // Update student NFC UID
  Future<void> updateStudentNfcUid(String studentId, String uid) async {
    final normalized = DatabaseHelper.normalizeNfcUid(uid) ?? uid.trim();
    await Supabase.instance.client
        .from('students')
        .update({'nfc_uid': normalized})
        .eq('student_id', studentId);
  }


}
