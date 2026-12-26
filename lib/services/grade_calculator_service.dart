import 'dart:convert';
import '../database_helper.dart';
import '../models/ecr_transmutation_model.dart';

/// Result of computing a subject's weighted and transmuted grade for a term.
class SubjectGradeResult {
  final double initialGrade;
  final double finalGrade;
  final bool hasScores;
  final double? wwAvg;
  final double? ptAvg;
  final double? teAvg;
  final List<Map<String, dynamic>> activeScores;

  const SubjectGradeResult({
    required this.initialGrade,
    required this.finalGrade,
    required this.hasScores,
    this.wwAvg,
    this.ptAvg,
    this.teAvg,
    this.activeScores = const [],
  });
}

/// Centralized grade calculation service ensuring consistent weighted and
/// DepEd-transmuted computation across dashboards, grade views, and reports.
class GradeCalculatorService {
  /// Canonical grading terms used across the system.
  static const List<String> gradingPeriods = [
    '1st Term',
    '2nd Term',
    '3rd Term',
  ];

  static bool _matchesCategory(String rawCategory, String targetKey) {
    final c = rawCategory.toLowerCase().trim();
    if (targetKey == 'ww') {
      return c.contains('written') || c == 'ww';
    }
    if (targetKey == 'pt') {
      return c.contains('performance') || c == 'pt';
    }
    if (targetKey == 'te') {
      return c.contains('exam') ||
          c.contains('test') ||
          c.contains('quarterly') ||
          c == 'qa' ||
          c == 'te';
    }
    return c == targetKey;
  }

  static List<String> _parseLabels(dynamic data, int fallbackCount, String prefix) {
    if (data is String && data.isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is List && decoded.isNotEmpty) {
          return decoded.map((e) => e.toString()).toList();
        }
      } catch (_) {}
    } else if (data is List && data.isNotEmpty) {
      return data.map((e) => e.toString()).toList();
    }
    return List<String>.generate(fallbackCount, (i) => '$prefix ${i + 1}');
  }

  static SubjectGradeResult computeSubjectGrade({
    required List<Map<String, dynamic>> subjectScores,
    Map<String, dynamic>? setup,
    EcrTransmutationTable? transTable,
    double classAttendancePct = 100.0,
  }) {
    if (subjectScores.isEmpty) {
      return const SubjectGradeResult(
        initialGrade: 0.0,
        finalGrade: 0.0,
        hasScores: false,
      );
    }

    final dbHelper = DatabaseHelper();

    if (setup == null) {
      double total = 0.0;
      double max = 0.0;
      for (final r in subjectScores) {
        total += (r['score'] as num?)?.toDouble() ?? 0.0;
        max += (r['total_score'] as num?)?.toDouble() ?? 0.0;
      }
      if (max <= 0) {
        return SubjectGradeResult(
          initialGrade: 0.0,
          finalGrade: 0.0,
          hasScores: false,
          activeScores: subjectScores,
        );
      }
      final initialGrade = (total / max) * 100.0;
      final finalGrade = dbHelper.transmuteGrade(initialGrade, customTable: transTable);
      return SubjectGradeResult(
        initialGrade: initialGrade,
        finalGrade: finalGrade,
        hasScores: true,
        activeScores: subjectScores,
      );
    }

    final wwCount = (setup['ww_items'] as num?)?.toInt() ?? 10;
    final ptCount = (setup['pt_items'] as num?)?.toInt() ?? 10;
    final teCount = (setup['te_items'] as num?)?.toInt() ?? 1;

    final wwLabels = _parseLabels(setup['ww_labels'], wwCount, 'Written Works').toSet();
    final ptLabels = _parseLabels(setup['pt_labels'], ptCount, 'Performance Tasks').toSet();
    final teLabels = _parseLabels(setup['te_labels'], teCount, 'Term Exams').toSet();

    final activeScores = subjectScores.where((r) {
      final label = r['item_label']?.toString() ?? '';
      final cat = r['category']?.toString() ?? '';
      final itemNum = int.tryParse(label.replaceAll(RegExp(r'[^0-9]'), ''));

      if (_matchesCategory(cat, 'ww')) {
        return wwLabels.contains(label) || (itemNum != null && itemNum <= wwCount);
      }
      if (_matchesCategory(cat, 'pt')) {
        return ptLabels.contains(label) || (itemNum != null && itemNum <= ptCount);
      }
      if (_matchesCategory(cat, 'te')) {
        return teLabels.contains(label) || (itemNum != null && itemNum <= teCount);
      }
      return false;
    }).toList();

    final wWW = (setup['ww_weight'] as num?)?.toDouble() ?? 30.0;
    final wPT = (setup['pt_weight'] as num?)?.toDouble() ?? 50.0;
    final wTE = (setup['te_weight'] as num?)?.toDouble() ?? 20.0;
    final wAttendance = (setup['attendance_weight'] as num?)?.toDouble() ?? 0.0;

    double categoryAvg(String targetKey) {
      final filtered = activeScores
          .where((r) => _matchesCategory(r['category']?.toString() ?? '', targetKey))
          .toList();
      if (filtered.isEmpty) return -1.0;

      double t = 0.0;
      double m = 0.0;
      for (final r in filtered) {
        t += (r['score'] as num?)?.toDouble() ?? 0.0;
        m += (r['total_score'] as num?)?.toDouble() ?? 0.0;
      }
      if (m <= 0) return -1.0;
      return (t / m) * 100.0;
    }

    double earned = 0.0;
    double totalWeight = 0.0;
    double? finalWwAvg;
    double? finalPtAvg;
    double? finalTeAvg;

    final wwAvg = categoryAvg('ww');
    if (wwAvg >= 0 && wWW > 0) {
      earned += wwAvg * (wWW / 100.0);
      totalWeight += (wWW / 100.0);
      finalWwAvg = wwAvg;
    }

    final ptAvg = categoryAvg('pt');
    if (ptAvg >= 0 && wPT > 0) {
      earned += ptAvg * (wPT / 100.0);
      totalWeight += (wPT / 100.0);
      finalPtAvg = ptAvg;
    }

    final teAvg = categoryAvg('te');
    if (teAvg >= 0 && wTE > 0) {
      earned += teAvg * (wTE / 100.0);
      totalWeight += (wTE / 100.0);
      finalTeAvg = teAvg;
    }

    if (wAttendance > 0) {
      earned += classAttendancePct * (wAttendance / 100.0);
      totalWeight += (wAttendance / 100.0);
    }

    if (totalWeight <= 0) {
      return SubjectGradeResult(
        initialGrade: 0.0,
        finalGrade: 0.0,
        hasScores: false,
        wwAvg: finalWwAvg,
        ptAvg: finalPtAvg,
        teAvg: finalTeAvg,
        activeScores: activeScores,
      );
    }

    final initialGrade = earned / totalWeight;
    final finalGrade = dbHelper.transmuteGrade(initialGrade, customTable: transTable);
    return SubjectGradeResult(
      initialGrade: initialGrade,
      finalGrade: finalGrade,
      hasScores: true,
      wwAvg: finalWwAvg,
      ptAvg: finalPtAvg,
      teAvg: finalTeAvg,
      activeScores: activeScores,
    );
  }
}
