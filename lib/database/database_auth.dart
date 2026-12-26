part of '../database_helper.dart';

extension DatabaseHelperAuth on DatabaseHelper {
  /// Sends a password reset email via Supabase Auth.
  Future<void> sendPasswordResetEmail(String email) async {
    await Supabase.instance.client.auth.resetPasswordForEmail(email.trim());
  }


  // Generate parent account manually
  Future<void> generateParentAccount(String parentEmail, String parentName, String studentName) async {
    final cleanEmail = parentEmail.trim();
    if (cleanEmail.isEmpty) return;

    await _invokeAdminManageUser({
      'action': 'create_user',
      'email': cleanEmail,
      'password': 'parent123',
      'role': 'parent',
      'mustChangePassword': true,
      'conflictOnExisting': true,
    });
  }

  // Get all users (for user management)
  Future<List<Map<String, dynamic>>> getAllUsers() async {
    final results = await Supabase.instance.client
        .from('users')
        .select('id, username, role')
        .order('role', ascending: true);
    return List<Map<String, dynamic>>.from(results);
  }

  // Create a new admin or staff account
  Future<void> createAdminAccount(String email, String password, {String role = 'admin'}) async {
    await _invokeAdminManageUser({
      'action': 'create_user',
      'email': email.trim(),
      'password': password,
      'role': role,
      'mustChangePassword': true,
      'conflictOnExisting': true,
    });
    await logAuditEvent(
      action: 'USER_CREATED',
      targetType: 'users',
      targetId: email.trim(),
      details: 'Created $role account',
    );
  }

  // Delete a user account from both Supabase Auth and public.users
  Future<void> deleteUser(String username) async {
    await _invokeAdminManageUser({
      'action': 'delete_user',
      'email': username.trim(),
    });
    await logAuditEvent(
      action: 'USER_DELETED',
      targetType: 'users',
      targetId: username.trim(),
      details: 'Deleted user account from Auth and database',
    );
  }


  // Admin Profile Picture
  Future<void> updateAdminProfilePicture(String email, String imagePath) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (imagePath.isEmpty) {
        await prefs.remove('profile_pic_admin_$email');
      } else {
        await prefs.setString('profile_pic_admin_$email', imagePath);
      }
    } catch (_) {}
  }

  Future<String?> getAdminProfilePicture(String email) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('profile_pic_admin_$email');
    } catch (_) {
      return null;
    }
  }


  // Old SQLite authentication method (fallback or initial load)
  Future<Map<String, dynamic>?> login(String username, String password) async {
    final hashedPassword = _hashPassword(password);
    final results = await Supabase.instance.client.from('users')
        .select()
        .eq('username', username)
        .eq('password', hashedPassword);
    if (results.isNotEmpty) return results.first;
    return null;
  }

  // Fetch user role based on username/email (Used after Firebase/Supabase Auth success)
  Future<Map<String, dynamic>?> getUserByUsername(String username) async {
    final results = await Supabase.instance.client.from('users')
        .select()
        .eq('username', username);
    if (results.isNotEmpty) return results.first;
    return null;
  }

  // Method to update password (synced between Supabase Auth and public.users)
  Future<int> updatePassword(String username, String newPassword) async {
    final cleanEmail = username.trim();
    final currentAuthEmail = Supabase.instance.client.auth.currentUser?.email?.toLowerCase();

    if (currentAuthEmail != null && currentAuthEmail == cleanEmail.toLowerCase()) {
      // Self password change: update Auth first (clears must_change_password flag)
      await Supabase.instance.client.auth.updateUser(
        UserAttributes(
          password: newPassword,
          data: {'must_change_password': false},
        ),
      );
      final hashedPassword = _hashPassword(newPassword);
      await Supabase.instance.client
          .from('users')
          .update({'password': hashedPassword})
          .ilike('username', cleanEmail);
    } else {
      // Admin reset for another user: delegate to service_role Edge Function
      await _invokeAdminManageUser({
        'action': 'reset_password',
        'email': cleanEmail,
        'newPassword': newPassword,
      });
      await logAuditEvent(
        action: 'PASSWORD_RESET',
        targetType: 'users',
        targetId: cleanEmail,
        details: 'Admin initiated password reset (must_change_password enabled)',
      );
    }
    return 1;
  }


  // Update FCM Token for user
  Future<void> updateUserFCMToken(String username, String token) async {
    try {
      await Supabase.instance.client
          .from('users')
          .update({'fcm_token': token})
          .eq('username', username);
    } catch (e) {
      print('Error updating FCM token: $e');
    }
  }
  // --- SCHOOL YEAR MANAGEMENT ---

}
