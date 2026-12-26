import 'package:flutter/material.dart';
import '../../database_helper.dart';

Future<void> showParentGradeBreakdownDialog(
  BuildContext context,
  Map<String, dynamic> subject,
) async {
  final studentId = subject['studentId']?.toString();
  final subjectCode = subject['subjectCode']?.toString();
  final section = subject['section']?.toString();
  final gradeLevel = subject['gradeLevel']?.toString();
  final gradingPeriod = subject['gradingPeriod']?.toString();
  final schoolYear = subject['schoolYear']?.toString();

  if (studentId == null || studentId.isEmpty || subjectCode == null) return;

  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => const Center(child: CircularProgressIndicator()),
  );

  try {
    final breakdown = await DatabaseHelper().getGradeBreakdown(
      studentId: studentId,
      subjectCode: subjectCode,
      sectionName: section ?? '',
      gradeLevel: gradeLevel ?? '',
      gradingPeriod: gradingPeriod ?? '1st Term',
      schoolYear: schoolYear ?? '',
    );

    if (!context.mounted) return;
    Navigator.pop(context); // Close loading dialog

    final double initialGrade = (breakdown['initialGrade'] as num?)?.toDouble() ?? 0.0;
    final double finalGrade = (breakdown['finalGrade'] as num?)?.toDouble() ?? 0.0;
    final bool hasScores = breakdown['hasScores'] == true;
    final String transScale = breakdown['transmutationScale']?.toString() ?? 'DepEd Base-70';

    Color gradeColor = const Color(0xFF64748B);
    String gradeStatus = 'No Grades';
    if (hasScores) {
      if (finalGrade >= 90) {
        gradeColor = const Color(0xFF0284C7);
        gradeStatus = 'Excellent';
      } else if (finalGrade >= 75) {
        gradeColor = const Color(0xFF059669);
        gradeStatus = 'Passed';
      } else {
        gradeColor = const Color(0xFFDC2626);
        gradeStatus = 'At-Risk';
      }
    }

    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 520),
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0D6EFD).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.analytics_rounded, color: Color(0xFF0D6EFD), size: 24),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            subject['subjectName']?.toString() ?? 'Subject Breakdown',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 17,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${gradingPeriod ?? '1st Term'} • ${section ?? ''}',
                            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, color: Color(0xFF94A3B8), size: 22),
                      onPressed: () => Navigator.pop(ctx),
                      splashRadius: 20,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: hasScores
                          ? [
                              gradeColor.withValues(alpha: 0.08),
                              gradeColor.withValues(alpha: 0.02),
                            ]
                          : [Colors.grey.shade100, Colors.grey.shade50],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: hasScores ? gradeColor.withValues(alpha: 0.25) : Colors.grey.shade300,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Current Running Grade',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF475569),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                hasScores ? finalGrade.toStringAsFixed(1) : 'N/A',
                                style: TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.w900,
                                  color: gradeColor,
                                  letterSpacing: -0.5,
                                ),
                              ),
                            ],
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: gradeColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: gradeColor.withValues(alpha: 0.3)),
                                ),
                                child: Text(
                                  gradeStatus,
                                  style: TextStyle(
                                    color: gradeColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              if (hasScores)
                                Text(
                                  'Raw Avg: ${initialGrade.toStringAsFixed(1)}%',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF64748B),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline_rounded, size: 14, color: Colors.blueGrey.shade400),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              hasScores
                                  ? 'Current running grade based on recorded assessments ($transScale). Unadministered tasks do not penalize this grade.'
                                  : 'No assessments or scores recorded by the teacher for this quarter yet.',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.blueGrey.shade600,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  'Assessment Components',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                ),
                const SizedBox(height: 10),
                if (breakdown['hasSetup'] == false) ...[
                  const Text(
                    'No detailed weight setup for this subject yet. Computed using raw averages.',
                    style: TextStyle(fontStyle: FontStyle.italic, color: Colors.grey, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  ...((breakdown['rawScores'] as List? ?? []).map((score) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              '${score['category']} - ${score['item_label']}',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          Text(
                            '${score['score']}/${score['total_score']}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                          ),
                        ],
                      ),
                    );
                  })),
                ] else ...[
                  ...((breakdown['components'] as Map<String, dynamic>)
                      .entries
                      .where((e) => (e.value['weight'] as num? ?? 0) > 0)
                      .map((e) {
                    final cat = e.key;
                    final data = e.value as Map<String, dynamic>;
                    final scores = data['scores'] as List? ?? [];
                    final bool compHasScores = data['hasScores'] == true;
                    final double compAvg = (data['average'] as num?)?.toDouble() ?? 0.0;
                    final double compWeight = (data['weight'] as num?)?.toDouble() ?? 0.0;
                    final double compEarned = (data['totalEarnedScore'] as num?)?.toDouble() ?? 0.0;
                    final double compMax = (data['totalMaxScore'] as num?)?.toDouble() ?? 0.0;

                    IconData catIcon = Icons.edit_note_rounded;
                    Color catColor = const Color(0xFF2563EB);
                    if (cat.toLowerCase().contains('performance')) {
                      catIcon = Icons.assignment_turned_in_rounded;
                      catColor = const Color(0xFF7C3AED);
                    } else if (cat.toLowerCase().contains('exam') || cat.toLowerCase().contains('test')) {
                      catIcon = Icons.fact_check_rounded;
                      catColor = const Color(0xFFD97706);
                    }

                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: catColor.withValues(alpha: 0.06),
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(11),
                                topRight: Radius.circular(11),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(catIcon, size: 18, color: catColor),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '$cat (${compWeight.toStringAsFixed(0)}%)',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: catColor,
                                    ),
                                  ),
                                ),
                                if (compHasScores)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: catColor.withValues(alpha: 0.2)),
                                    ),
                                    child: Text(
                                      '${compAvg.toStringAsFixed(1)}% Avg',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11,
                                        color: catColor,
                                      ),
                                    ),
                                  )
                                else
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF1F5F9),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: const Color(0xFFCBD5E1)),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.hourglass_empty_rounded, size: 10, color: Color(0xFF64748B)),
                                        SizedBox(width: 4),
                                        Text(
                                          'Pending',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFF64748B),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (compHasScores) ...[
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                children: [
                                  ...scores.map((score) {
                                    final double sVal = (score['score'] as num?)?.toDouble() ?? 0.0;
                                    final double tVal = (score['total_score'] as num?)?.toDouble() ?? 0.0;
                                    final double pct = tVal > 0 ? (sVal / tVal) * 100 : 0.0;
                                    return Padding(
                                      padding: const EdgeInsets.only(bottom: 6),
                                      child: Row(
                                        children: [
                                          const Icon(Icons.check_circle_rounded, size: 14, color: Color(0xFF10B981)),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              score['item_label']?.toString() ?? 'Assessment',
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                                color: Color(0xFF334155),
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '${sVal.toStringAsFixed(0)}/${tVal.toStringAsFixed(0)}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                              color: Color(0xFF1E293B),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFE2E8F0),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              '${pct.toStringAsFixed(0)}%',
                                              style: const TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                color: Color(0xFF475569),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                                  const Divider(height: 12, color: Color(0xFFE2E8F0)),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text(
                                        'Total Points Earned:',
                                        style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                                      ),
                                      Text(
                                        '${compEarned.toStringAsFixed(0)} / ${compMax.toStringAsFixed(0)} pts',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF334155),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ] else ...[
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              child: Row(
                                children: [
                                  Icon(Icons.schedule_rounded, size: 14, color: Color(0xFF94A3B8)),
                                  SizedBox(width: 6),
                                  Text(
                                    'No recorded assessments for this component yet.',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontStyle: FontStyle.italic,
                                      color: Color(0xFF94A3B8),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  })),
                ],
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(ctx),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0D6EFD),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Close', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  } catch (e) {
    if (!context.mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Error loading breakdown: $e')),
    );
  }
}
