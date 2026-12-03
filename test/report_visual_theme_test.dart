import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:solid_waste_operations/core/services/report_theme.dart';

void main() {
  test('daily reports and shared identity take their palette from the theme', () {
    for (final name in ['daily_work_report_pdf.dart','official_report_header.dart','official_report_footer.dart']) {
      final source=File('lib/core/services/$name').readAsStringSync();
      expect(source, isNot(contains('PdfColors.')),reason:name);
      expect(source, isNot(contains('PdfColor.fromInt')),reason:name);
      expect(source, isNot(contains('BarcodeWidget')),reason:'QR is deferred');
    }
  });
  test('status chip labels preserve all workflow states and neutral unknowns', () {
    expect(ReportTheme.statusLabel('draft'),'مسودة');
    expect(ReportTheme.statusLabel('submitted'),'مرسل للمراجعة');
    expect(ReportTheme.statusLabel('approved'),'معتمد');
    expect(ReportTheme.statusLabel('closed'),'مغلق');
    expect(ReportTheme.statusLabel('needs_edits'),'بحاجة إلى تعديل');
    expect(ReportTheme.statusLabel('unknown'),'مسودة');
    expect(ReportTheme.statusInk('submitted'),ReportTheme.primary);
    expect(ReportTheme.statusInk('needs_edits'),ReportTheme.warning);
  });
  test('portrait photo geometry is 4:3 and worker names have the widest column', () {
    expect(ReportTheme.photoWidth / ReportTheme.photoHeight,closeTo(4/3,.0001));
    final widths=ReportTheme.tableWeights(['اسم العامل','الحالة','الحضور','الانصراف','ملاحظة']);
    expect(widths.first,greaterThan(widths[2]));
    expect(widths.first,greaterThan(widths.last));
  });
}
