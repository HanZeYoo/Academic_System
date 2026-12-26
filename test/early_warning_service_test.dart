import 'package:academic_system/services/early_warning_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EarlyWarningService.evaluateScores', () {
    test('remains on-track at boundary (2 missed, 2 sub-75)', () {
      final res = EarlyWarningService.evaluateScores(
        studentId: 'S1',
        studentName: 'Test Student',
        subjectCode: 'MATH7',
        gradingPeriod: '1st Term',
        studentScores: [
          {'score': 0, 'total_score': 20},
          {'score': 0, 'total_score': 20},
          {'score': 5, 'total_score': 20}, // raw 25% -> transmuted < 75
          {'score': 6, 'total_score': 20}, // raw 30% -> transmuted < 75
          {'score': 20, 'total_score': 20},
        ],
      );

      expect(res.missedCount, 2);
      expect(res.subPassingCount, 2);
      expect(res.isRuleATriggered, isFalse);
      expect(res.isRuleBTriggered, isFalse);
      expect(res.isAtRisk, isFalse);
    });

    test('triggers Rule A when missed assessments > 2', () {
      final res = EarlyWarningService.evaluateScores(
        studentId: 'S2',
        studentName: 'Missed Student',
        subjectCode: 'ENG7',
        gradingPeriod: '1st Term',
        studentScores: [
          {'score': 0, 'total_score': 10},
          {'score': 0, 'total_score': 10},
          {'score': 0, 'total_score': 10},
          {'score': 9, 'total_score': 10},
        ],
      );

      expect(res.isRuleATriggered, isTrue);
      expect(res.isRuleBTriggered, isFalse);
      expect(res.isAtRisk, isTrue);
      expect(res.shortBadgeText, 'At-Risk (Non-Submission)');
    });

    test('triggers Rule B when sub-75 scores >= 3', () {
      final res = EarlyWarningService.evaluateScores(
        studentId: 'S3',
        studentName: 'Struggling Student',
        subjectCode: 'SCI7',
        gradingPeriod: '1st Term',
        studentScores: [
          {'score': 5, 'total_score': 20},
          {'score': 4, 'total_score': 20},
          {'score': 6, 'total_score': 20},
        ],
      );

      expect(res.isRuleATriggered, isFalse);
      expect(res.isRuleBTriggered, isTrue);
      expect(res.isAtRisk, isTrue);
      expect(res.shortBadgeText, 'At-Risk (Sub-Passing)');
    });

    test('triggers dual factors when both Rule A and Rule B fire', () {
      final res = EarlyWarningService.evaluateScores(
        studentId: 'S4',
        studentName: 'Dual Risk',
        subjectCode: 'FIL7',
        gradingPeriod: '1st Term',
        studentScores: [
          {'score': 0, 'total_score': 20},
          {'score': 0, 'total_score': 20},
          {'score': 0, 'total_score': 20},
          {'score': 5, 'total_score': 20},
          {'score': 5, 'total_score': 20},
          {'score': 5, 'total_score': 20},
        ],
      );

      expect(res.isRuleATriggered, isTrue);
      expect(res.isRuleBTriggered, isTrue);
      expect(res.shortBadgeText, 'At-Risk (Dual Factors)');
    });

    test('evaluateClassScores groups records per student', () {
      final map = EarlyWarningService.evaluateClassScores(
        students: [
          {'student_id': 'A', 'name': 'Alice'},
          {'student_id': 'B', 'name': 'Bob'},
        ],
        allScores: [
          {'student_id': 'A', 'score': 10, 'total_score': 10},
          {'student_id': 'B', 'score': 0, 'total_score': 10},
          {'student_id': 'B', 'score': 0, 'total_score': 10},
          {'student_id': 'B', 'score': 0, 'total_score': 10},
        ],
        subjectCode: 'MATH7',
        gradingPeriod: '1st Term',
      );

      expect(map['A']?.isAtRisk, isFalse);
      expect(map['B']?.isAtRisk, isTrue);
    });
  });
}
