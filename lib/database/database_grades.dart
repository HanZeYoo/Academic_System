part of '../database_helper.dart';

extension DatabaseHelperGrades on DatabaseHelper {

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
    final aliases = DatabaseHelper.getPeriodAliases(quarter);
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
    final aliases = DatabaseHelper.getPeriodAliases(quarter);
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
    final aliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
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


  // Clear scores for class before batch import to guarantee clean overwrite on re-import
  Future<void> clearScoresForClassPeriod({
    required String subjectCode,
    required String sectionName,
    required String gradeLevel,
    required String gradingPeriod,
    String? schoolYear,
  }) async {
    final aliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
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
    final periodAliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
    final catAliases = DatabaseHelper.getCategoryAliases(category);
    final itmAliases = DatabaseHelper.getItemAliases(category, itemLabel);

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
        final res = GradeCalculatorService.computeSubjectGrade(
          subjectScores: scores,
          setup: setup,
          transTable: transTable,
          classAttendancePct: attendancePct,
        );
        if (res.hasScores) {
          sumQ += res.finalGrade;
          countQ++;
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
          final res = GradeCalculatorService.computeSubjectGrade(
            subjectScores: scores,
            setup: setup,
            transTable: transTable,
            classAttendancePct: attendancePct,
          );
          if (res.hasScores) {
            sumQ += res.finalGrade;
            countQ++;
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
    final aliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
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
          activeAliases.addAll(DatabaseHelper.getItemAliases(category, l).map((a) => a.toLowerCase().trim()));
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
    final aliases = DatabaseHelper.getPeriodAliases(data['grading_period']?.toString() ?? '');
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

    final aliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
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
      DateTime.now().add(DatabaseHelper._entityCacheTtl),
    );
    return map;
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


  /// Save detected transmutation table for a class / subject (persists locally and to Supabase)
  Future<void> saveTransmutationTable(String subjectCode, String section, EcrTransmutationTable table) async {
    final exactKey = DatabaseHelper._normalizeTransKey(subjectCode, section);
    final subjectKey = DatabaseHelper._normalizeTransKey(subjectCode);

    DatabaseHelper._transmutationCache[exactKey] = table;
    DatabaseHelper._transmutationCache[subjectKey] = table;
    DatabaseHelper._missingTransmutationKeys.remove(exactKey);
    DatabaseHelper._missingTransmutationKeys.remove(subjectKey);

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
    final exactKey = DatabaseHelper._normalizeTransKey(subjectCode, section);
    final subjectKey = DatabaseHelper._normalizeTransKey(subjectCode);

    if (DatabaseHelper._transmutationCache.containsKey(exactKey)) {
      return DatabaseHelper._transmutationCache[exactKey];
    }
    if (DatabaseHelper._transmutationCache.containsKey(subjectKey)) {
      return DatabaseHelper._transmutationCache[subjectKey];
    }

    final client = _tryGetSupabaseClient();
    final missingUntil = DatabaseHelper._missingTransmutationKeys[exactKey];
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
            DatabaseHelper._transmutationCache[matchedKey] = table;
            DatabaseHelper._transmutationCache[exactKey] = table;
            DatabaseHelper._missingTransmutationKeys.remove(exactKey);
            try {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString('ecr_transmutation_$matchedKey', jsonEncode(table.toJson()));
            } catch (_) {}
            return table;
          }
        } else {
          DatabaseHelper._missingTransmutationKeys[exactKey] = DateTime.now().add(const Duration(seconds: 60));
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
            DatabaseHelper._transmutationCache[exactKey] = table;
          } else {
            DatabaseHelper._transmutationCache[subjectKey] = table;
          }
          return table;
        }
      }
    } catch (_) {}

    return null;
  }

  /// Synchronously get cached transmutation table if already loaded in memory
  EcrTransmutationTable? getCachedTransmutationTable(String subjectCode, [String? section]) {
    final exactKey = DatabaseHelper._normalizeTransKey(subjectCode, section);
    final subjectKey = DatabaseHelper._normalizeTransKey(subjectCode);
    return DatabaseHelper._transmutationCache[exactKey] ?? DatabaseHelper._transmutationCache[subjectKey];
  }

  // Base-70 Transmutation: Raw score of 70 = 75.
  // Dynamic: adapts automatically to custom ECR transmutation table or passing threshold if detected.
  double transmuteGrade(
    double initialGrade, {
    EcrTransmutationTable? customTable,
    double? passingRawThreshold,
  }) {
    // 1. If explicit or active custom table is detected, use exact lookup
    final activeTable = customTable ?? DatabaseHelper._activeTransmutationTable;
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
      final aliases = DatabaseHelper.getPeriodAliases(gradingPeriod);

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
      final key = DatabaseHelper.buildScoreCompositeKey(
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
      final key = DatabaseHelper.buildScoreCompositeKey(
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

    final aliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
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


}
