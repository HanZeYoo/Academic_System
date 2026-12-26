part of '../database_helper.dart';

extension DatabaseHelperSchoolYear on DatabaseHelper {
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
        _activeSchoolYearCache = _TimedCacheEntry(year, DateTime.now().add(DatabaseHelper._schoolYearCacheTtl));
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
      _allSchoolYearsCache = _TimedCacheEntry(years, DateTime.now().add(DatabaseHelper._schoolYearCacheTtl));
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
    _activeSchoolYearCache = _TimedCacheEntry(yearLabel, DateTime.now().add(DatabaseHelper._schoolYearCacheTtl));
    _allSchoolYearsCache = null;
  }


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
          : DatabaseHelper._jhsNextGrade[gradeLevel] ?? gradeLevel;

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


}
