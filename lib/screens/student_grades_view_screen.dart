import 'package:flutter/material.dart';
import '../database_helper.dart';
import '../services/grade_calculator_service.dart';
import '../services/report_service.dart';
import '../utils/role_theme.dart';
import '../widgets/skeleton_loader.dart';

class StudentGradesViewScreen extends StatefulWidget {
  final String username;
  const StudentGradesViewScreen({super.key, required this.username});

  @override
  State<StudentGradesViewScreen> createState() => _StudentGradesViewScreenState();
}

class _StudentGradesViewScreenState extends State<StudentGradesViewScreen> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _scores = [];
  List<Map<String, dynamic>> _remarks = [];
  String? _selectedSchoolYear;
  List<String> _schoolYears = [];
  String _selectedPeriod = 'All Terms';
  static const List<String> _periodOptions = [
    'All Terms',
    ...GradeCalculatorService.gradingPeriods,
  ];
  Map<String, Map<String, dynamic>?> _setupsByKey = {};
  Map<String, dynamic> _transBySubject = {};
  Map<String, double> _subjectComputedGrades = {};
  bool _isExportingSf9 = false;
  Map<String, dynamic>? _studentProfile;

  final theme = RoleTheme.studentTheme;

  @override
  void initState() {
    super.initState();
    _loadScores();
  }

  Future<void> _loadScores({bool isRefresh = false}) async {
    if (!isRefresh) {
      setState(() => _isLoading = true);
    }
    final db = DatabaseHelper();

    final selectedYear = _selectedSchoolYear;
    final initialResults = await Future.wait([
      db.getAllSchoolYears(),
      db.getActiveSchoolYear(),
      db.getStudentAllRemarksByEmail(widget.username),
      db.getStudentByEmail(widget.username),
      if (selectedYear != null) db.getStudentAllScores(widget.username, selectedYear),
    ]);

    final years = initialResults[0] as List<String>;
    final activeYear = initialResults[1] as String;
    final remarks = initialResults[2] as List<Map<String, dynamic>>;
    final student = initialResults[3] as Map<String, dynamic>?;
    final gradeLevel = student?['grade_level']?.toString() ?? '';
    final sectionName = student?['section']?.toString() ?? '';

    final List<Map<String, dynamic>> scores;
    if (selectedYear != null) {
      scores = initialResults[4] as List<Map<String, dynamic>>;
    } else {
      _selectedSchoolYear = activeYear;
      scores = await db.getStudentAllScores(widget.username, _selectedSchoolYear);
    }

    // Pre-fetch setups & transmutation tables for unique (subject, period) pairs
    final Map<String, ({String subj, String period})> uniqueSetupKeys = {};
    final Set<String> uniqueSubjects = {};
    for (final s in scores) {
      final subj = s['subject_code']?.toString() ?? '';
      final period = s['grading_period']?.toString() ?? '';
      if (subj.isEmpty) continue;
      uniqueSubjects.add(subj);
      if (period.isNotEmpty) {
        uniqueSetupKeys['$subj|$period'] = (subj: subj, period: period);
      }
    }

    final setupFutures = uniqueSetupKeys.entries.map((e) async {
      final setup = await db.getAssessmentSetup(
        subjectCode: e.value.subj,
        sectionName: sectionName,
        gradeLevel: gradeLevel,
        gradingPeriod: e.value.period,
      );
      return MapEntry(e.key, setup);
    });
    final transFutures = uniqueSubjects.map((subj) async {
      final table = await db.getTransmutationTable(subj, sectionName);
      return MapEntry(subj, table);
    });

    final setupResults = await Future.wait(setupFutures);
    final transResults = await Future.wait(transFutures);

    final setupsByKey = Map<String, Map<String, dynamic>?>.fromEntries(setupResults);
    final transBySubject = Map<String, dynamic>.fromEntries(transResults);

    if (mounted) {
      setState(() {
        _schoolYears = years.isNotEmpty ? years : [activeYear];
        _scores = scores;
        _remarks = remarks;
        _studentProfile = student;
        _setupsByKey = setupsByKey;
        _transBySubject = transBySubject;
        _recomputeSubjectGrades();
        _isLoading = false;
      });
    }
  }

  void _recomputeSubjectGrades() {
    final computed = <String, double>{};
    final filtered = _filteredScores;
    final bySubject = <String, List<Map<String, dynamic>>>{};
    for (final s in filtered) {
      final code = s['subject_code']?.toString() ?? 'Unknown Subject';
      bySubject.putIfAbsent(code, () => []).add(s);
    }

    for (final entry in bySubject.entries) {
      final subj = entry.key;
      final subjScores = entry.value;
      final transTable = _transBySubject[subj];

      if (_selectedPeriod != 'All Terms') {
        final periodKey = '$subj|${subjScores.first['grading_period'] ?? _selectedPeriod}';
        final setup = _setupsByKey[periodKey] ?? _setupsByKey['$subj|$_selectedPeriod'];
        final res = GradeCalculatorService.computeSubjectGrade(
          subjectScores: subjScores,
          setup: setup,
          transTable: transTable,
        );
        if (res.hasScores) computed[subj] = res.finalGrade;
      } else {
        final byPeriod = <String, List<Map<String, dynamic>>>{};
        for (final s in subjScores) {
          final p = s['grading_period']?.toString() ?? '';
          byPeriod.putIfAbsent(p, () => []).add(s);
        }
        double sum = 0;
        int count = 0;
        for (final pEntry in byPeriod.entries) {
          final setup = _setupsByKey['$subj|${pEntry.key}'];
          final res = GradeCalculatorService.computeSubjectGrade(
            subjectScores: pEntry.value,
            setup: setup,
            transTable: transTable,
          );
          if (res.hasScores) {
            sum += res.finalGrade;
            count++;
          }
        }
        if (count > 0) computed[subj] = sum / count;
      }
    }
    _subjectComputedGrades = computed;
  }

  List<Map<String, dynamic>> get _filteredScores {
    if (_selectedPeriod == 'All Terms') return _scores;
    final aliases = DatabaseHelper.getPeriodAliases(_selectedPeriod).toSet();
    return _scores.where((s) => aliases.contains(s['grading_period']?.toString())).toList();
  }

  List<Map<String, dynamic>> get _filteredRemarks {
    if (_selectedPeriod == 'All Terms') return _remarks;
    final aliases = DatabaseHelper.getPeriodAliases(_selectedPeriod).toSet();
    return _remarks.where((r) => aliases.contains(r['grading_period']?.toString())).toList();
  }

  Future<void> _downloadSf9ReportCard() async {
    setState(() => _isExportingSf9 = true);
    try {
      final db = DatabaseHelper();
      final attendance = await db.getStudentAttendance(widget.username, _selectedSchoolYear);
      int present = 0, late = 0, absent = 0;
      for (final r in attendance) {
        final st = (r['status'] ?? '').toString().toLowerCase();
        if (st == 'present') present++;
        else if (st == 'late') late++;
        else if (st == 'absent') absent++;
      }

      // Build per-subject term ratings across 1st–3rd Term
      final bySubject = <String, List<Map<String, dynamic>>>{};
      final subjectNames = <String, String>{};
      for (final s in _scores) {
        final code = s['subject_code']?.toString() ?? '';
        if (code.isEmpty) continue;
        bySubject.putIfAbsent(code, () => []).add(s);
        subjectNames.putIfAbsent(code, () => s['subject_name']?.toString() ?? code);
      }

      final List<Map<String, dynamic>> sf9Subjects = [];
      double sumFinals = 0;
      int countFinals = 0;

      for (final entry in bySubject.entries) {
        final code = entry.key;
        final subjScores = entry.value;
        final transTable = _transBySubject[code];
        final Map<String, double?> termGrades = {};

        for (final term in GradeCalculatorService.gradingPeriods) {
          final aliases = DatabaseHelper.getPeriodAliases(term).toSet();
          final termScores = subjScores
              .where((r) => aliases.contains(r['grading_period']?.toString()))
              .toList();
          if (termScores.isEmpty) {
            termGrades[term] = null;
            continue;
          }
          final setupKey = '$code|${termScores.first['grading_period']}';
          final res = GradeCalculatorService.computeSubjectGrade(
            subjectScores: termScores,
            setup: _setupsByKey[setupKey] ?? _setupsByKey['$code|$term'],
            transTable: transTable,
          );
          termGrades[term] = res.hasScores ? res.finalGrade : null;
        }

        final validTerms = termGrades.values.whereType<double>().toList();
        final finalRating = validTerms.isNotEmpty
            ? validTerms.reduce((a, b) => a + b) / validTerms.length
            : 0.0;
        if (finalRating > 0) {
          sumFinals += finalRating;
          countFinals++;
        }

        sf9Subjects.add({
          'subjectName': subjectNames[code] ?? code,
          'term1': termGrades['1st Term'],
          'term2': termGrades['2nd Term'],
          'term3': termGrades['3rd Term'],
          'finalRating': finalRating,
        });
      }

      final overallAvg = countFinals > 0 ? sumFinals / countFinals : 0.0;
      await ReportService.generateSF9ReportCardPDF(
        studentName: _studentProfile?['name']?.toString() ?? widget.username,
        studentId: _studentProfile?['student_id']?.toString() ?? '',
        gradeLevel: _studentProfile?['grade_level']?.toString() ?? '',
        section: _studentProfile?['section']?.toString() ?? '',
        schoolYear: _selectedSchoolYear ?? 'Active S.Y.',
        subjects: sf9Subjects,
        overallAverage: overallAvg,
        attendanceSummary: {'present': present, 'late': late, 'absent': absent},
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error generating SF9 report card: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingSf9 = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return SkeletonPresets.cardList(
        itemCount: 5,
        showHeader: true,
        showStats: true,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      );
    }

    // Group filtered scores by subject_code
    final visibleScores = _filteredScores;
    final visibleRemarks = _filteredRemarks;
    final Map<String, List<Map<String, dynamic>>> groupedScores = {};
    for (var score in visibleScores) {
      final subjectCode = score['subject_code'] ?? 'Unknown Subject';
      groupedScores.putIfAbsent(subjectCode, () => []).add(score);
    }

    return RefreshIndicator(
      color: theme.primary,
      onRefresh: () => _loadScores(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 18.0, vertical: 20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top Header & Filter Row
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 12,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        gradient: theme.cardGradient,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: theme.primary.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Icon(Icons.school_rounded, color: Colors.white, size: 22),
                    ),
                    const SizedBox(width: 14),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Academic Grades',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0F172A),
                            letterSpacing: -0.3,
                          ),
                        ),
                        Text(
                          'Detailed score breakdown & teacher feedback',
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedPeriod,
                          icon: Icon(Icons.keyboard_arrow_down_rounded, color: theme.primary),
                          style: TextStyle(
                            color: theme.primaryDark,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                          onChanged: (String? newValue) {
                            if (newValue != null && newValue != _selectedPeriod) {
                              setState(() {
                                _selectedPeriod = newValue;
                                _recomputeSubjectGrades();
                              });
                            }
                          },
                          items: _periodOptions
                              .map((p) => DropdownMenuItem<String>(value: p, child: Text(p)))
                              .toList(),
                        ),
                      ),
                    ),
                    if (_schoolYears.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.04),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _selectedSchoolYear,
                            icon: Icon(Icons.keyboard_arrow_down_rounded, color: theme.primary),
                            style: TextStyle(
                              color: theme.primaryDark,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                            onChanged: (String? newValue) {
                              if (newValue != null && newValue != _selectedSchoolYear) {
                                setState(() {
                                  _selectedSchoolYear = newValue;
                                  _loadScores();
                                });
                              }
                            },
                            items: _schoolYears.map<DropdownMenuItem<String>>((String value) {
                              return DropdownMenuItem<String>(
                                value: value,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.calendar_today_rounded, size: 14, color: Color(0xFF64748B)),
                                    const SizedBox(width: 8),
                                    Text(value),
                                  ],
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    OutlinedButton.icon(
                      onPressed: _isExportingSf9 ? null : _downloadSf9ReportCard,
                      icon: _isExportingSf9
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.picture_as_pdf_rounded, size: 16),
                      label: const Text('SF9 PDF', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: theme.primary,
                        backgroundColor: Colors.white,
                        side: BorderSide(color: theme.primary.withValues(alpha: 0.4)),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 18),

            // Metric Summary Row
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                if (width < 600) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 175,
                          child: _buildMetricTile(
                            label: 'Enrolled Subjects',
                            value: groupedScores.length.toString(),
                            icon: Icons.auto_stories_rounded,
                            color: theme.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 175,
                          child: _buildMetricTile(
                            label: 'Assessment Items',
                            value: visibleScores.length.toString(),
                            icon: Icons.checklist_rounded,
                            color: const Color(0xFF10B981),
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 175,
                          child: _buildMetricTile(
                            label: 'Teacher Notes',
                            value: visibleRemarks.length.toString(),
                            icon: Icons.comment_outlined,
                            color: const Color(0xFFF59E0B),
                          ),
                        ),
                      ],
                    ),
                  );
                }
                return Row(
                  children: [
                    Expanded(
                      child: _buildMetricTile(
                        label: 'Enrolled Subjects',
                        value: groupedScores.length.toString(),
                        icon: Icons.auto_stories_rounded,
                        color: theme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildMetricTile(
                        label: 'Assessment Items',
                        value: visibleScores.length.toString(),
                        icon: Icons.checklist_rounded,
                        color: const Color(0xFF10B981),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildMetricTile(
                        label: 'Teacher Notes',
                        value: visibleRemarks.length.toString(),
                        icon: Icons.comment_outlined,
                        color: const Color(0xFFF59E0B),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 22),

            // Content List
            if (groupedScores.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: theme.primary.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.assignment_outlined, size: 40, color: theme.primary),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'No grades recorded yet',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Scores for the selected academic term will appear here once published by your instructors.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                    ),
                  ],
                ),
              )
            else
              ...groupedScores.keys.map(
                (subjectCode) => _buildSubjectScores(subjectCode, groupedScores[subjectCode]!),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetricTile({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                Text(
                  label,
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubjectScores(String subjectCode, List<Map<String, dynamic>> subjectScores) {
    final subjectName = subjectScores.isNotEmpty ? (subjectScores.first['subject_name'] ?? '') : '';
    final subjectRemarks = _filteredRemarks.where((r) => r['subject_code'] == subjectCode).toList();
    final computedGrade = _subjectComputedGrades[subjectCode];
    final hasGrade = computedGrade != null && computedGrade > 0;
    final Color gradeColor = !hasGrade
        ? Colors.grey
        : computedGrade >= 90
            ? const Color(0xFF0284C7)
            : computedGrade >= 75
                ? const Color(0xFF059669)
                : const Color(0xFFDC2626);
    final String gradeStatus = !hasGrade
        ? 'N/A'
        : computedGrade >= 75
            ? 'Passed'
            : 'At-Risk';

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          leading: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: theme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              subjectCode,
              style: TextStyle(
                color: theme.primary,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
          ),
          title: Text(
            subjectName.isNotEmpty ? subjectName : subjectCode,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: Color(0xFF0F172A),
            ),
          ),
          subtitle: Text(
            '${subjectScores.length} assessment ${subjectScores.length == 1 ? 'item' : 'items'} • ${subjectRemarks.length} feedback',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
          ),
          trailing: hasGrade
              ? Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: gradeColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: gradeColor.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    '${computedGrade.toStringAsFixed(0)}% • $gradeStatus',
                    style: TextStyle(
                      color: gradeColor,
                      fontWeight: FontWeight.bold,
                      fontSize: 11.5,
                    ),
                  ),
                )
              : null,
          children: [
            const Divider(height: 1, color: Color(0xFFF1F5F9)),
            ...subjectScores.map((score) {
              final category = score['category'] ?? '';
              final itemLabel = score['item_label'] ?? '';
              final points = score['score']?.toString() ?? '0';
              final total = score['total_score']?.toString() ?? '0';
              final period = score['grading_period'] ?? '';

              final ptsNum = double.tryParse(points) ?? 0;
              final totNum = double.tryParse(total) ?? 0;
              final pct = totNum > 0 ? (ptsNum / totNum) * 100 : 0.0;
              final isPassing = pct >= 75.0;

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 18.0, vertical: 12.0),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: Color(0xFFF8FAFC))),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        period,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF475569),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$category: $itemLabel',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Score percentage: ${pct.toStringAsFixed(1)}%',
                            style: TextStyle(
                              fontSize: 11,
                              color: isPassing ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: isPassing
                            ? const Color(0xFF10B981).withValues(alpha: 0.1)
                            : const Color(0xFFEF4444).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: isPassing
                              ? const Color(0xFF10B981).withValues(alpha: 0.3)
                              : const Color(0xFFEF4444).withValues(alpha: 0.3),
                        ),
                      ),
                      child: Text(
                        '$points / $total',
                        style: TextStyle(
                          color: isPassing ? const Color(0xFF047857) : const Color(0xFFB91C1C),
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
            ...subjectRemarks.map((r) {
              return Container(
                margin: const EdgeInsets.all(12),
                padding: const EdgeInsets.all(14.0),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFBBF7D0)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.format_quote_rounded, color: Color(0xFF16A34A), size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Teacher Feedback (${r['grading_period'] ?? 'General'})',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: Color(0xFF15803D),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            r['remark'] ?? '',
                            style: const TextStyle(
                              color: Color(0xFF166534),
                              fontSize: 13,
                              fontStyle: FontStyle.italic,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}
