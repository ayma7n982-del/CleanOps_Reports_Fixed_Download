import 'package:flutter_test/flutter_test.dart';
import 'package:solid_waste_operations/core/services/attendance_report_display.dart';
import 'package:solid_waste_operations/core/services/monthly_attendance_rows.dart';

void main() {
  test('monthly attendance localizes role labels without rewriting personal names', () {
    final rows = MonthlyAttendanceRows([
      {'id': 'w', 'name': 'اسم أول', 'nameEn': 'First Name', 'role': 'worker_with_cart'},
      {'id': 's', 'name': 'اسم المشرف', 'role': 'group_supervisor'},
    ], []);
    expect(rows.labelFor('worker:w'), 'اسم أول (عامل بكارة)');
    expect(rows.labelFor('worker:w', english: true), 'First Name (Worker with cart)');
    expect(rows.labelFor('worker:s', english: true), 'اسم المشرف (Group supervisor)');
  });

  test('known municipality, council and trial cycle labels use English', () {
    expect(attendanceInstitutionName('بلدية بني سهيلا', english: true), 'Bani Suheila Municipality');
    expect(attendanceInstitutionName('مجلس الخدمات المشترك', english: true), 'Joint Services Council');
    expect(attendanceCycleName('دورة تجريبية ٢٠٢٧', english: true), 'Trial cycle 2027');
  });
}
