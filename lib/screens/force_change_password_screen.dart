import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../database_helper.dart';
import '../utils/dialog_utils.dart';
import '../utils/password_policy.dart';
import 'admin_dashboard.dart';
import 'login_screen.dart';
import 'parent_dashboard_screen.dart';
import 'student_dashboard_screen.dart';
import 'student_profile_setup_screen.dart';
import 'teacher_dashboard_screen.dart';

class ForceChangePasswordScreen extends StatefulWidget {
  final String username;
  final String role;
  final String? deepLinkRoute;
  final bool isRecovery;

  const ForceChangePasswordScreen({
    super.key,
    required this.username,
    required this.role,
    this.deepLinkRoute,
    this.isRecovery = false,
  });

  @override
  State<ForceChangePasswordScreen> createState() =>
      _ForceChangePasswordScreenState();
}

class _ForceChangePasswordScreenState extends State<ForceChangePasswordScreen> {
  final TextEditingController _newPasswordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _isSaving = false;
  String? _errorText;

  @override
  void dispose() {
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final newPassword = _newPasswordController.text;
    final confirmPassword = _confirmPasswordController.text;

    final validationError = PasswordPolicy.validateNewPassword(
      newPassword,
      confirmPassword: confirmPassword,
    );
    if (validationError != null) {
      setState(() => _errorText = validationError);
      return;
    }

    setState(() {
      _errorText = null;
      _isSaving = true;
    });

    try {
      final db = DatabaseHelper();
      final effectiveEmail = widget.username.trim().isNotEmpty
          ? widget.username.trim()
          : (Supabase.instance.client.auth.currentUser?.email ?? '');

      if (effectiveEmail.isEmpty) {
        await Supabase.instance.client.auth.updateUser(
          UserAttributes(
            password: newPassword,
            data: {'must_change_password': false},
          ),
        );
      } else {
        await db.updatePassword(effectiveEmail, newPassword);
      }

      if (!mounted) return;
      setState(() => _isSaving = false);

      await AestheticDialogs.showSuccessDialog(
        context,
        title: 'Password Updated',
        message: widget.isRecovery
            ? 'Your password has been reset. You can now sign in with your new password.'
            : 'Your password has been updated successfully. Welcome to NotifyED!',
      );
      if (!mounted) return;

      if (widget.isRecovery) {
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(
            builder: (_) => const LoginScreen(isLoggingOut: true),
          ),
          (_) => false,
        );
        return;
      }

      await _navigateToPortal(effectiveEmail);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorText = AestheticDialogs.getCleanErrorMessage(e);
      });
    }
  }

  Future<void> _navigateToPortal(String email) async {
    final role = widget.role.toLowerCase();
    if (role == 'teacher') {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => TeacherDashboardScreen(username: email),
        ),
      );
    } else if (role == 'student') {
      final studentData = await DatabaseHelper().getStudentByEmail(email);
      if (!mounted) return;
      final isProfileIncomplete = studentData != null &&
          (studentData['address'] == null ||
              studentData['address'].toString().trim().isEmpty);
      if (isProfileIncomplete) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => StudentProfileSetupScreen(studentData: studentData),
          ),
        );
      } else {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => StudentDashboardScreen(username: email),
          ),
        );
      }
    } else if (role == 'parent') {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => ParentDashboardScreen(
            username: email,
            initialMenu:
                widget.deepLinkRoute == 'notifications' ? 'Notifications' : null,
          ),
        ),
      );
    } else {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => AdminDashboard(
            username: email,
            adminRole: widget.role.isNotEmpty ? widget.role : 'admin',
          ),
        ),
      );
    }
  }

  Widget _buildRuleRow(bool satisfied, String label) {
    final color = satisfied ? const Color(0xFF059669) : const Color(0xFF64748B);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(
            satisfied ? Icons.check_circle_rounded : Icons.circle_outlined,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 12,
              color: color,
              fontWeight: satisfied ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const primaryBlue = Color(0xFF2B81B7);
    const deepNavy = Color(0xFF0F2B48);
    final pwd = _newPasswordController.text;
    final hasMinLen = pwd.length >= PasswordPolicy.minLength;
    final hasLetterAndDigit =
        RegExp(r'[A-Za-z]').hasMatch(pwd) && RegExp(r'\d').hasMatch(pwd);
    final matchesConfirm =
        pwd.isNotEmpty && pwd == _confirmPasswordController.text;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFFEAF5FD),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Container(
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: const Color(0xFFD6E9F8)),
                    boxShadow: [
                      BoxShadow(
                        color: primaryBlue.withValues(alpha: 0.1),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: primaryBlue.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.lock_reset_rounded,
                            color: primaryBlue,
                            size: 32,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        widget.isRecovery
                            ? 'Reset Your Password'
                            : 'Create a New Password',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.outfit(
                          fontSize: 23,
                          fontWeight: FontWeight.bold,
                          color: deepNavy,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        widget.isRecovery
                            ? 'Enter a strong new password for your NotifyED account.'
                            : 'For your security, please replace your temporary password before continuing.',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.poppins(
                          fontSize: 13,
                          color: const Color(0xFF486581),
                          height: 1.45,
                        ),
                      ),
                      if (widget.username.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            widget.username,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.poppins(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: deepNavy,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 22),
                      TextField(
                        controller: _newPasswordController,
                        obscureText: _obscureNew,
                        onChanged: (_) => setState(() => _errorText = null),
                        decoration: InputDecoration(
                          labelText: 'New Password',
                          prefixIcon: const Icon(Icons.lock_outline_rounded),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureNew
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_rounded,
                            ),
                            onPressed: () =>
                                setState(() => _obscureNew = !_obscureNew),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _confirmPasswordController,
                        obscureText: _obscureConfirm,
                        onChanged: (_) => setState(() => _errorText = null),
                        onSubmitted: (_) {
                          if (!_isSaving) _submit();
                        },
                        decoration: InputDecoration(
                          labelText: 'Confirm New Password',
                          prefixIcon: const Icon(Icons.lock_rounded),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureConfirm
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_rounded,
                            ),
                            onPressed: () => setState(
                              () => _obscureConfirm = !_obscureConfirm,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Password Requirements',
                              style: GoogleFonts.poppins(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: deepNavy,
                              ),
                            ),
                            _buildRuleRow(
                              hasMinLen,
                              'At least ${PasswordPolicy.minLength} characters',
                            ),
                            _buildRuleRow(
                              hasLetterAndDigit,
                              'Contains both letters and numbers',
                            ),
                            _buildRuleRow(
                              matchesConfirm,
                              'Passwords match',
                            ),
                          ],
                        ),
                      ),
                      if (_errorText != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEF2F2),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFFFECACA)),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: Color(0xFFDC2626),
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _errorText!,
                                  style: GoogleFonts.poppins(
                                    fontSize: 12,
                                    color: const Color(0xFFB91C1C),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      SizedBox(
                        height: 48,
                        child: ElevatedButton(
                          onPressed: _isSaving ? null : _submit,
                          child: _isSaving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text('Update Password & Continue'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _isSaving
                            ? null
                            : () {
                                Navigator.pushAndRemoveUntil(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const LoginScreen(isLoggingOut: true),
                                  ),
                                  (_) => false,
                                );
                              },
                        child: Text(
                          'Sign Out',
                          style: GoogleFonts.poppins(
                            fontSize: 13,
                            color: const Color(0xFF64748B),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
