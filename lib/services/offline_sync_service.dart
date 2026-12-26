import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists offline attendance batches in SharedPreferences and replays them
/// once connectivity is restored. Deduplicates by `(class_name, date)`.
class OfflineSyncService {
  static const String _queueKey = 'offline_attendance_queue_v1';

  static Future<List<Map<String, dynamic>>> getPendingAttendanceBatches() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_queueKey);
    if (raw == null || raw.isEmpty) return [];

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<int> getPendingCount() async {
    final batches = await getPendingAttendanceBatches();
    return batches.length;
  }

  static Future<void> enqueueAttendanceBatch({
    required String className,
    required String date,
    required List<Map<String, dynamic>> records,
  }) async {
    final queue = await getPendingAttendanceBatches();
    // Deduplicate: latest save for the same class + date replaces older queued snapshot.
    queue.removeWhere(
      (item) =>
          item['class_name']?.toString() == className &&
          item['date']?.toString() == date,
    );

    queue.add({
      'class_name': className,
      'date': date,
      'records': records.map((r) => Map<String, dynamic>.from(r)).toList(),
      'queued_at': DateTime.now().toIso8601String(),
    });

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_queueKey, jsonEncode(queue));
  }

  /// Attempts to flush all queued batches using [saver].
  /// Returns the number of batches successfully synced. Failed batches remain queued.
  static Future<int> syncPendingAttendance(
    Future<void> Function(
      List<Map<String, dynamic>> records, {
      required String className,
      required String date,
    }) saver,
  ) async {
    final queue = await getPendingAttendanceBatches();
    if (queue.isEmpty) return 0;

    final List<Map<String, dynamic>> remaining = [];
    int syncedCount = 0;

    for (final batch in queue) {
      final className = batch['class_name']?.toString() ?? '';
      final date = batch['date']?.toString() ?? '';
      final rawRecords = batch['records'];

      if (className.isEmpty || date.isEmpty || rawRecords is! List) {
        continue;
      }

      final records = rawRecords
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      try {
        await saver(records, className: className, date: date);
        syncedCount++;
      } catch (_) {
        remaining.add(batch);
      }
    }

    final prefs = await SharedPreferences.getInstance();
    if (remaining.isEmpty) {
      await prefs.remove(_queueKey);
    } else {
      await prefs.setString(_queueKey, jsonEncode(remaining));
    }

    return syncedCount;
  }

  static Future<void> clearQueue() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_queueKey);
  }
}
