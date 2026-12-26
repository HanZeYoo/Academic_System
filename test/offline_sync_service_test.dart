import 'package:academic_system/services/offline_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('OfflineSyncService', () {
    test('enqueues and deduplicates batches by className and date', () async {
      await OfflineSyncService.enqueueAttendanceBatch(
        className: 'MATH7 - Grade 7 - A',
        date: '2026-12-26',
        records: [{'student_id': '001', 'status': 'Present'}],
      );
      await OfflineSyncService.enqueueAttendanceBatch(
        className: 'MATH7 - Grade 7 - A',
        date: '2026-12-26',
        records: [{'student_id': '001', 'status': 'Absent'}],
      );

      final pending = await OfflineSyncService.getPendingAttendanceBatches();
      expect(pending.length, 1);
      expect(pending.first['records'][0]['status'], 'Absent');
    });

    test('syncPendingAttendance clears queue when all succeed', () async {
      await OfflineSyncService.enqueueAttendanceBatch(
        className: 'MATH7 - Grade 7 - A',
        date: '2026-12-26',
        records: [{'student_id': '001', 'status': 'Present'}],
      );
      await OfflineSyncService.enqueueAttendanceBatch(
        className: 'SCI7 - Grade 7 - A',
        date: '2026-12-26',
        records: [{'student_id': '001', 'status': 'Late'}],
      );

      final synced = await OfflineSyncService.syncPendingAttendance(
        (records, {required className, required date}) async {},
      );
      expect(synced, 2);
      expect(await OfflineSyncService.getPendingCount(), 0);
    });

    test('keeps failed batches in queue on partial sync failure', () async {
      await OfflineSyncService.enqueueAttendanceBatch(
        className: 'GOOD - Grade 7 - A',
        date: '2026-12-26',
        records: [{'student_id': '001', 'status': 'Present'}],
      );
      await OfflineSyncService.enqueueAttendanceBatch(
        className: 'FAIL - Grade 7 - A',
        date: '2026-12-26',
        records: [{'student_id': '002', 'status': 'Absent'}],
      );

      final synced = await OfflineSyncService.syncPendingAttendance(
        (records, {required className, required date}) async {
          if (className.startsWith('FAIL')) {
            throw Exception('SocketException: offline');
          }
        },
      );

      expect(synced, 1);
      final remaining = await OfflineSyncService.getPendingAttendanceBatches();
      expect(remaining.length, 1);
      expect(remaining.first['class_name'], 'FAIL - Grade 7 - A');
    });
  });
}
