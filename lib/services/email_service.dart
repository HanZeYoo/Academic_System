import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class EmailService {
  static Future<bool> sendEmail({
    required String toEmail,
    required String subject,
    required String messageText,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final bool emailEnabled = prefs.getBool('pref_email_notifications') ?? true;
      if (!emailEnabled) {
        debugPrint('EmailService: Email notifications disabled by user preferences.');
        return true;
      }

      final cleanEmail = toEmail.trim();
      if (cleanEmail.isEmpty) {
        debugPrint('EmailService: Empty recipient email.');
        return false;
      }

      final res = await Supabase.instance.client.functions
          .invoke(
            'send-email',
            body: {
              'toEmail': cleanEmail,
              'subject': subject,
              'messageText': messageText,
            },
          )
          .timeout(const Duration(seconds: 20));

      if (res.status == 200 && res.data is Map && res.data['success'] == true) {
        return true;
      }

      final errMsg = (res.data is Map ? res.data['error'] : res.data)?.toString() ??
          'HTTP ${res.status}';
      debugPrint('EmailService: send-email failed: $errMsg');
      return false;
    } catch (e) {
      debugPrint('EmailService: Error invoking send-email: $e');
      return false;
    }
  }
}
