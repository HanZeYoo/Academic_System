part of '../database_helper.dart';

extension DatabaseHelperAttendance on DatabaseHelper {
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
