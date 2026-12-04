import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solid_waste_operations/core/services/report_format.dart';
import 'package:solid_waste_operations/presentation/screens/monthly_attendance_report_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Export the municipality monthly attendance sample using the app renderer', () async {
    SharedPreferences.setMockInitialValues({});
    await ReportFormat.initialize();
    final month = DateTime(2026, 11);
    final roster = <Map<String, dynamic>>[
      for (var group = 1; group <= 5; group++)
        for (var person = 0; person <= 7; person++)
          {
            'id': '$group-$person',
            'name': person == 0 ? 'مشرف تجريبي $group' : 'عامل تجريبي $group-$person',
            'role': person == 0 ? 'group_supervisor' : person <= 2 ? 'worker_with_cart' : 'worker',
            'municipalityName': 'بلدية بني سهيلا',
            'councilName': 'مجلس الخدمات المشترك',
            'cycleName': 'دورة تجريبية 2027',
          },
    ];
    final workDays = [
      for (var day = 1; day <= 30; day++)
        if (DateTime(2026, 11, day).weekday <= DateTime.friday) day,
    ].take(20).toList();
    final records = <Map<String, dynamic>>[
      for (final (index, person) in roster.indexed)
        for (final day in workDays)
          {
            'workerId': person['id'],
            'workDate': DateTime(2026, 11, day),
            'status': (index + day) % 17 == 0
                ? 'excused_absence'
                : (index + day) % 13 == 0
                    ? 'absent'
                    : 'present',
          },
    ];
    final bytes = await renderMonthlyAttendanceFixture(
      month: month, roster: roster, records: records,
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    final file = File('build/sample_reports/monthly_municipality.pdf');
    await file.create(recursive: true);
    await file.writeAsBytes(bytes);
    final english = await renderMonthlyAttendanceFixture(
      month: month, roster: roster, records: records, english: true,
    );
    expect(String.fromCharCodes(english.take(5)), '%PDF-');
    await File('build/sample_reports/monthly_municipality_en.pdf').writeAsBytes(english);
  });
}
