class PasswordPolicy {
  static const int minLength = 8;

  static final RegExp _hasLetter = RegExp(r'[A-Za-z]');
  static final RegExp _hasDigit = RegExp(r'\d');

  /// Returns a human-readable validation error message, or `null` if valid.
  static String? validateNewPassword(
    String password, {
    String? confirmPassword,
    String? disallowedPassword,
  }) {
    if (password.isEmpty) {
      return 'Please enter a new password.';
    }
    if (password.length < minLength) {
      return 'Password must be at least $minLength characters.';
    }
    if (!_hasLetter.hasMatch(password) || !_hasDigit.hasMatch(password)) {
      return 'Password must include both letters and numbers.';
    }
    if (disallowedPassword != null &&
        disallowedPassword.isNotEmpty &&
        password == disallowedPassword) {
      return 'New password must be different from your current password.';
    }
    if (confirmPassword != null && password != confirmPassword) {
      return 'New password and confirm password do not match.';
    }
    return null;
  }
}
