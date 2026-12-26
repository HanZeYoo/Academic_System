import 'package:academic_system/services/grade_calculator_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GradeCalculatorService.computeSubjectGrade', () {
    test('returns empty result when subjectScores is empty', () {
      final res = GradeCalculatorService.computeSubjectGrade(
        subjectScores: const [],
        setup: {'ww_weight': 30, 'pt_weight': 50, 'te_weight': 20},
      );
      expect(res.hasScores, isFalse);
      expect(res.finalGrade, 0.0);
      expect(res.initialGrade, 0.0);
    });

    test('computes weighted WW/PT/TE and transmutes using setup', () {
      final res = GradeCalculatorService.computeSubjectGrade(
        subjectScores: [
          {'category': 'Written Works', 'item_label': 'Written Works 1', 'score': 80, 'total_score': 100},
          {'category': 'Performance Tasks', 'item_label': 'Performance Tasks 1', 'score': 90, 'total_score': 100},
          {'category': 'Term Exams', 'item_label': 'Term Exams 1', 'score': 70, 'total_score': 100},
        ],
        setup: {
          'ww_weight': 30,
          'pt_weight': 50,
          'te_weight': 20,
          'ww_items': 5,
          'pt_items': 5,
          'te_items': 1,
        },
      );

      // Expected initial = 80*0.3 + 90*0.5 + 70*0.2 = 24 + 45 + 14 = 83.0
      expect(res.hasScores, isTrue);
      expect(res.initialGrade, closeTo(83.0, 0.001));
      expect(res.wwAvg, closeTo(80.0, 0.001));
      expect(res.ptAvg, closeTo(90.0, 0.001));
      expect(res.teAvg, closeTo(70.0, 0.001));
      expect(res.finalGrade, greaterThan(0.0));
    });

    test('includes attendance weight when attendance_weight > 0', () {
      final res = GradeCalculatorService.computeSubjectGrade(
        subjectScores: [
          {'category': 'Written Works', 'item_label': 'WW 1', 'score': 80, 'total_score': 100},
        ],
        setup: {
          'ww_weight': 80,
          'pt_weight': 0,
          'te_weight': 0,
          'attendance_weight': 20,
          'ww_items': 3,
          'pt_items': 0,
          'te_items': 0,
        },
        classAttendancePct: 100.0,
      );

      // Expected initial = 80*0.8 + 100*0.2 = 84.0
      expect(res.hasScores, isTrue);
      expect(res.initialGrade, closeTo(84.0, 0.001));
    });

    test('filters out items exceeding configured item counts', () {
      final res = GradeCalculatorService.computeSubjectGrade(
        subjectScores: [
          {'category': 'Written Works', 'item_label': 'Written Works 1', 'score': 90, 'total_score': 100},
          {'category': 'Written Works', 'item_label': 'Written Works 5', 'score': 10, 'total_score': 100},
        ],
        setup: {
          'ww_weight': 100,
          'pt_weight': 0,
          'te_weight': 0,
          'ww_items': 2,
          'pt_items': 0,
          'te_items': 0,
        },
      );

      expect(res.activeScores.length, 1);
      expect(res.initialGrade, closeTo(90.0, 0.001));
    });

    test('falls back to raw ratio transmutation when setup is null', () {
      final res = GradeCalculatorService.computeSubjectGrade(
        subjectScores: [
          {'category': 'Written Works', 'item_label': 'Quiz 1', 'score': 40, 'total_score': 50},
          {'category': 'Performance Tasks', 'item_label': 'Lab 1', 'score': 40, 'total_score': 50},
        ],
        setup: null,
      );

      expect(res.hasScores, isTrue);
      expect(res.initialGrade, closeTo(80.0, 0.001));
      expect(res.finalGrade, greaterThan(0.0));
    });
  });
}
