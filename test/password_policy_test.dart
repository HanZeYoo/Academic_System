import 'package:academic_system/utils/password_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PasswordPolicy.validateNewPassword', () {
    test('rejects empty password', () {
      expect(PasswordPolicy.validateNewPassword(''), isNotNull);
    });

    test('rejects passwords shorter than 8 characters', () {
      expect(PasswordPolicy.validateNewPassword('Abc1234'), isNotNull);
    });

    test('rejects passwords without digits', () {
      expect(PasswordPolicy.validateNewPassword('OnlyLetters'), isNotNull);
    });

    test('rejects passwords without letters', () {
      expect(PasswordPolicy.validateNewPassword('1234567890'), isNotNull);
    });

    test('rejects mismatched confirmation password', () {
      expect(
        PasswordPolicy.validateNewPassword(
          'StrongPass1',
          confirmPassword: 'StrongPass2',
        ),
        isNotNull,
      );
    });

    test('rejects password equal to current password', () {
      expect(
        PasswordPolicy.validateNewPassword(
          'StrongPass1',
          confirmPassword: 'StrongPass1',
          disallowedPassword: 'StrongPass1',
        ),
        isNotNull,
      );
    });

    test('accepts valid strong password matching confirmation', () {
      expect(
        PasswordPolicy.validateNewPassword(
          'NotifyEd2026',
          confirmPassword: 'NotifyEd2026',
          disallowedPassword: 'OldPassword1',
        ),
        isNull,
      );
    });
  });
}
