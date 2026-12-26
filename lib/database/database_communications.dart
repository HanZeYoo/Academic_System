part of '../database_helper.dart';

extension DatabaseHelperCommunications on DatabaseHelper {
  // Add Announcement
  Future<void> addAnnouncement(Map<String, dynamic> announcementData) async {
    await Supabase.instance.client.from('announcements').insert(announcementData);
  }


  // Get Announcements
  Future<List<Map<String, dynamic>>> getAnnouncements(
    String? username, {
    String? role,
    bool includeArchived = false,
  }) async {
    late final List<dynamic> results;
    if (role == 'student' && username != null) {
      final s = await getStudentByEmail(username);
      if (s != null) {
        final sectionPattern = '${s["grade_level"]} - ${s["section"]}%';
        results = await Supabase.instance.client.from('announcements')
            .select()
            .or('audience.eq.System-wide,audience.eq.All Students,audience.like.$sectionPattern')
            .order('is_pinned', ascending: false)
            .order('id', ascending: false);
      } else {
        results = await Supabase.instance.client.from('announcements')
            .select()
            .or('audience.eq.System-wide,audience.eq.All Students')
            .order('is_pinned', ascending: false)
            .order('id', ascending: false);
      }
    } else if (username != null && role != 'admin') {
      results = await Supabase.instance.client.from('announcements')
          .select()
          .or('author.eq.$username,audience.eq.System-wide,audience.eq.All Teachers')
          .order('is_pinned', ascending: false)
          .order('id', ascending: false);
    } else {
      results = await Supabase.instance.client.from('announcements')
          .select()
          .order('is_pinned', ascending: false)
          .order('id', ascending: false);
    }

    final list = List<Map<String, dynamic>>.from(results);
    final List<dynamic> expiredIds = [];
    for (final a in list) {
      if (DatabaseHelper.shouldAutoArchiveAnnouncement(a)) {
        a['status'] = 'Archived';
        if (a['id'] != null) {
          expiredIds.add(a['id']);
        }
      }
    }

    if (expiredIds.isNotEmpty) {
      try {
        await Supabase.instance.client
            .from('announcements')
            .update({'status': 'Archived'})
            .inFilter('id', expiredIds);
      } catch (e) {
        print('Error auto-archiving expired announcements: $e');
      }
    }

    if (!includeArchived) {
      return list.where((a) => !DatabaseHelper.isAnnouncementArchived(a)).toList();
    }
    return list;
  }

  // Delete Announcement
  Future<void> deleteAnnouncement(int id) async {
    await Supabase.instance.client.from('announcements').delete().eq('id', id);
  }

  // Update Announcement
  Future<void> updateAnnouncement(int id, Map<String, dynamic> announcementData) async {
    await Supabase.instance.client.from('announcements').update(announcementData).eq('id', id);
  }

  // Archive Announcement (unpins so it does not remain pinned in archive)
  Future<void> archiveAnnouncement(int id) async {
    await Supabase.instance.client
        .from('announcements')
        .update({'status': 'Archived', 'is_pinned': 0})
        .eq('id', id);
  }

  // Restore Archived Announcement (refreshes date_posted so it stays active for another 30 days)
  Future<void> restoreAnnouncement(int id) async {
    final today = DateTime.now().toString().split(' ')[0];
    await Supabase.instance.client
        .from('announcements')
        .update({'status': 'Active', 'date_posted': today})
        .eq('id', id);
  }

  // --- NOTIFICATIONS --- //
  Future<int> insertNotification(Map<String, dynamic> notification) async {
    await Supabase.instance.client.from('notifications').insert(notification);
    return 1;
  }

  Future<void> insertNotificationsBatch(List<Map<String, dynamic>> notifications) async {
    if (notifications.isEmpty) return;
    await Supabase.instance.client.from('notifications').insert(notifications);
  }

  Future<List<Map<String, dynamic>>> getNotificationsForUser(String username) async {
    final results = await Supabase.instance.client.from('notifications')
        .select()
        .eq('receiver_username', username)
        .order('id', ascending: false);
    return List<Map<String, dynamic>>.from(results);
  }

  Future<List<Map<String, dynamic>>> getNotificationsSentBy(String senderUsername) async {
    final results = await Supabase.instance.client.from('notifications')
        .select()
        .eq('sender_username', senderUsername)
        .order('id', ascending: false);
    return List<Map<String, dynamic>>.from(results);
  }

  Future<void> markNotificationAsRead(int id) async {
    await Supabase.instance.client.from('notifications').update({'status': 'Read'}).eq('id', id);
  }

  Future<void> markAllNotificationsAsRead(String username) async {
    await Supabase.instance.client
        .from('notifications')
        .update({'status': 'Read'})
        .eq('receiver_username', username)
        .neq('status', 'Read');
  }

  // ── Audit Logs (Immutable Activity Trail) ─────────────────────────────────

  Future<void> logAuditEvent({
    required String action,
    required String targetType,
    String? targetId,
    String? details,
    String? actorEmail,
  }) async {
    try {
      final client = _tryGetSupabaseClient();
      if (client == null) return;
      final email = (actorEmail?.trim().isNotEmpty == true)
          ? actorEmail!.trim()
          : (client.auth.currentUser?.email ?? 'system');

      String role = '';
      if (email != 'system') {
        try {
          final row = await client
              .from('users')
              .select('role')
              .ilike('username', email)
              .limit(1)
              .maybeSingle();
          role = row?['role']?.toString() ?? '';
        } catch (_) {}
      }

      await client.from('audit_logs').insert({
        'actor_email': email,
        'actor_role': role,
        'action': action,
        'target_type': targetType,
        'target_id': targetId,
        'details': details,
      });
    } catch (e) {
      // Never block primary user flow if audit_logs table is not yet created.
      print('Audit log skipped ($action): $e');
    }
  }

  Future<List<Map<String, dynamic>>> getAuditLogs({
    int limit = 200,
    String? actionFilter,
  }) async {
    var query = Supabase.instance.client.from('audit_logs').select();
    if (actionFilter != null && actionFilter.isNotEmpty && actionFilter != 'All') {
      query = query.ilike('action', '%$actionFilter%');
    }
    final results = await query.order('created_at', ascending: false).limit(limit);
    return List<Map<String, dynamic>>.from(results);
  }

  // ── AI Intervention Plans (Persistent Tracking) ───────────────────────────

  Future<int?> saveInterventionPlan({
    required String studentId,
    required String studentEmail,
    required String studentName,
    required String parentEmail,
    required String schoolYear,
    required String gradingPeriod,
    required String riskLevel,
    required String planText,
  }) async {
    try {
      final res = await Supabase.instance.client
          .from('intervention_plans')
          .insert({
            'student_id': studentId,
            'student_email': studentEmail,
            'student_name': studentName,
            'parent_email': parentEmail,
            'school_year': schoolYear,
            'grading_period': gradingPeriod,
            'risk_level': riskLevel,
            'plan_text': planText,
            'status': 'Pending',
          })
          .select('id')
          .single();
      return (res['id'] as num?)?.toInt();
    } catch (e) {
      print('Note: intervention_plans insert skipped: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> getLatestInterventionPlan({
    required String studentEmail,
    required String schoolYear,
    required String gradingPeriod,
  }) async {
    try {
      final results = await Supabase.instance.client
          .from('intervention_plans')
          .select()
          .eq('student_email', studentEmail)
          .eq('school_year', schoolYear)
          .eq('grading_period', gradingPeriod)
          .order('created_at', ascending: false)
          .limit(1);
      if (results.isNotEmpty) {
        return Map<String, dynamic>.from(results.first);
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  Future<bool> updateInterventionPlanStatus(int id, String status) async {
    try {
      await Supabase.instance.client.from('intervention_plans').update({
        'status': status,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        if (status == 'Acknowledged')
          'acknowledged_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', id);
      return true;
    } catch (e) {
      print('Note: intervention_plans status update skipped: $e');
      return false;
    }
  }


}
