part of '../database_helper.dart';

extension DatabaseHelperTeachers on DatabaseHelper {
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
          DateTime.now().add(DatabaseHelper._entityCacheTtl),
        );
      }
      return map;
    }
    if (key.isNotEmpty) {
      _teacherEmailCache[key] = _TimedCacheEntry(null, DateTime.now().add(DatabaseHelper._entityCacheTtl));
    }
    return null;
  }

  // Get teacher record by teacher ID
  Future<Map<String, dynamic>?> getTeacherByTeacherId(String teacherId) async {
    final results = await Supabase.instance.client.from('teachers').select().eq('teacher_id', teacherId).limit(1);
    return results.isNotEmpty ? results.first : null;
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
    return results.isNotEmpty ? results.first : null;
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


}
