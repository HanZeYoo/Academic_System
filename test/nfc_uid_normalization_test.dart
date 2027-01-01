import 'package:academic_system/database_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DatabaseHelper.normalizeNfcUid', () {
    test('returns null for null, empty, or whitespace-only input', () {
      expect(DatabaseHelper.normalizeNfcUid(null), isNull);
      expect(DatabaseHelper.normalizeNfcUid(''), isNull);
      expect(DatabaseHelper.normalizeNfcUid('   '), isNull);
    });

    test('normalizes colon-separated hex UIDs to uppercase 2-digit bytes', () {
      expect(DatabaseHelper.normalizeNfcUid('04:a1:2b:3c'), '04:A1:2B:3C');
      expect(DatabaseHelper.normalizeNfcUid('  4:a1:2b:3c  '), '04:A1:2B:3C');
    });

    test('normalizes hyphen- and space-separated hex UIDs to colon format', () {
      expect(DatabaseHelper.normalizeNfcUid('04-A1-2B-3C'), '04:A1:2B:3C');
      expect(DatabaseHelper.normalizeNfcUid('04 a1 2b 3c'), '04:A1:2B:3C');
    });

    test('normalizes continuous 8-, 14-, and 20-char hex UIDs', () {
      expect(DatabaseHelper.normalizeNfcUid('04a12b3c'), '04:A1:2B:3C');
      expect(
        DatabaseHelper.normalizeNfcUid('04a12b3c4d5e6f'),
        '04:A1:2B:3C:4D:5E:6F',
      );
      expect(
        DatabaseHelper.normalizeNfcUid('04a12b3c4d5e6f708192'),
        '04:A1:2B:3C:4D:5E:6F:70:81:92',
      );
    });

    test('preserves decimal/custom RFID formats as trimmed uppercase', () {
      expect(DatabaseHelper.normalizeNfcUid('  0012345678  '), '0012345678');
    });
  });
}
