import '../../core/services/official_report_footer.dart';
import '../../core/services/official_report_header.dart';
import '../widgets/app_navigation_bar.dart';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../core/services/report_branding_store.dart';
import 'package:provider/provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../core/services/auth_service.dart';
import '../../core/models/core_models.dart';
import '../../core/localization.dart';
import '../../core/services/data_service.dart';
import '../../core/services/pdf_file_saver.dart';
import 'cycle_manual_attendance_screen.dart';
import '../../core/services/monthly_attendance_rows.dart';
import '../../core/services/attendance_report_display.dart';

/// Calendar-style attendance matrix. Rows are people; columns are calendar days.
/// It uses real attendance operations already stored in the offline-first cache.
class MonthlyAttendanceReportScreen extends StatefulWidget {
  const MonthlyAttendanceReportScreen({super.key});
  @override
  State<MonthlyAttendanceReportScreen> createState() => _MonthlyAttendanceReportScreenState();
}

class _MonthlyAttendanceReportScreenState extends State<MonthlyAttendanceReportScreen> {
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  String periodMode = 'month';
  bool exporting = false;
  int page = 0;
  static const pageSize = 20;
  List<Map<String, dynamic>> roster = [];

  @override
  void initState() { super.initState(); _loadRoster(); }
  Future<void> _loadRoster() async {
    final user = context.read<AuthService>().currentUser;
    if (user == null || Firebase.apps.isEmpty) return;
    try {
      final collected = <Map<String, dynamic>>[];
      for (final role in ['worker', 'worker_with_cart', 'group_supervisor']) {
        Query<Map<String, dynamic>> query = FirebaseFirestore.instance.collection('users').where('role', isEqualTo: role).limit(1500);
        if (user.role == 'municipality_coordinator') {
          query = query.where('municipalityCoordinatorId', isEqualTo: user.id);
        } else if (user.role == 'group_supervisor' || user.role == 'worker') {
          final groupId = (user.groupId ?? '').trim();
          if (groupId.isEmpty) continue;
          query = query.where('groupId', isEqualTo: groupId);
        } else if (user.role != 'donor_manager' && user.role != 'jsc_coordinator') {
          continue;
        }
        final snap = await query.get();
        for (final d in snap.docs) {
          final x = d.data();
          if (x['isActive'] == false) continue;
          if (user.role == 'jsc_coordinator') {
            final scope = user.scope.trim();
            final council = '${x['councilName'] ?? x['councilId'] ?? ''}'.trim();
            final municipality = '${x['municipalityName'] ?? x['municipality'] ?? x['scope'] ?? ''}'.trim();
            if (scope.isEmpty || scope == 'all' || scope == 'assigned_only' || (council != scope && municipality != scope)) continue;
          }
          collected.add({'id': d.id, ...x, 'workerRole': role});
        }
      }
      if (mounted) setState(() => roster = collected);
    } catch (_) { /* Cached attendance remains available when roster access is offline. */ }
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<LocaleController>();
    final arabic = locale.isArabic;
    String t(String ar, String en) => arabic ? ar : en;
    final data = context.watch<DataService>();
    final currentUser = context.watch<AuthService>().currentUser;
    final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
    final first = DateTime(month.year, month.month, 1);
    final startDay = periodMode == 'second' ? 16 : 1;
    final endDay = periodMode == 'first' ? 15 : daysInMonth;
    final records = data.operations.where((e) {
      if (e['_entity'] != 'attendance' || e['isDeleted'] == true || !_canViewAttendance(e, currentUser)) return false;
      final date = MonthlyAttendanceRows.workDay(e);
      return date != null && date.year == month.year && date.month == month.month && date.day >= startDay && date.day <= endDay;
    }).toList();

    final matrix = MonthlyAttendanceRows(roster, records);
    final sortedIds = matrix.ids;
    final pages = (sortedIds.length / pageSize).ceil();
    final currentPage = pages == 0 ? 0 : page.clamp(0, pages - 1).toInt();
    final visibleIds = sortedIds.skip(currentPage * pageSize).take(pageSize);
    final statusByPersonDay = matrix.statuses;
    final presentCount = statusByPersonDay.values.where((s) => s == 'present' || s == 'حضور').length;
    final absentCount = statusByPersonDay.values.where((s) => ['absent', 'غياب', 'excused_absence', 'unexcused_absence'].contains(s)).length;
    final lateCount = statusByPersonDay.values.where((s) => s == 'late' || s == 'متأخر').length;
    final leaveCount = statusByPersonDay.values.where((s) => s == 'leave' || s == 'إجازة' || s == 'on_leave').length;
    final classifiedCount = presentCount + absentCount + lateCount + leaveCount;
    final attendanceRate = classifiedCount == 0 ? 0.0 : 100 * presentCount / classifiedCount;
    final headerBg = Theme.of(context).colorScheme.surfaceContainerHighest;

    return Directionality(
      textDirection: arabic ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(bottom: const AppNavigationBar(), title: Text(t('التقرير الشهري للحضور', 'Monthly Attendance Report'))),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              IconButton(tooltip: t('الشهر السابق', 'Previous month'), onPressed: () => setState(() { month = DateTime(month.year, month.month - 1); page = 0; }), icon: const Icon(Icons.chevron_left)),
              Expanded(child: Center(child: Text(_monthLabel(arabic), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)))),
              IconButton(tooltip: t('الشهر التالي', 'Next month'), onPressed: () => setState(() { month = DateTime(month.year, month.month + 1); page = 0; }), icon: const Icon(Icons.chevron_right)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              _summaryTile(t('إجمالي العاملين', 'Total personnel'), '${sortedIds.length}', Colors.blue),
              _summaryTile(t('الحاضرون', 'Present'), '$presentCount', Colors.green),
              _summaryTile(t('الغائبون', 'Absent'), '$absentCount', Colors.red),
              _summaryTile(t('المتأخرون', 'Late'), '$lateCount', Colors.orange),
              _summaryTile(t('الإجازات', 'On leave'), '$leaveCount', Colors.deepPurple),
              _summaryTile(t('نسبة الحضور', 'Attendance rate'), '${attendanceRate.toStringAsFixed(1)}%', Colors.teal),
            ]),
          ),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => CycleManualAttendanceScreen(people: roster))),
              icon: const Icon(Icons.edit_calendar),
              label: Text(t('إدخال يدوي لدورة تتجاوز 60 يومًا', 'Enter attendance for a cycle longer than 60 days')),
            ),
          )),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), child: Wrap(spacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(t('نوع التقرير', 'Report period')),
            DropdownButton<String>(
              value: periodMode,
              items: [
                DropdownMenuItem(value: 'month', child: Text(t('شهري', 'Full month'))),
                DropdownMenuItem(value: 'first', child: Text(t('نصف شهري 1–15', 'First half (1–15)'))),
                DropdownMenuItem(value: 'second', child: Text(t('نصف شهري 16–النهاية', 'Second half (16–end)'))),
              ],
              onChanged: (value) { if (value != null) setState(() { periodMode = value; page = 0; }); },
            ),
            Text('${month.year}-${month.month.toString().padLeft(2, '0')} | $startDay–$endDay'),
          ])),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
            _legend(t('حضور', 'Present'), Colors.green), const SizedBox(width: 12), _legend(t('غياب', 'Absent'), Colors.red), const SizedBox(width: 12), _legend(t('لا يوجد تسجيل', 'No entry'), Colors.grey), if (statusByPersonDay.containsValue('conflict')) Text(t(' ! تعارض', ' ! Conflict')),
          ])),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
            Text(t('لغة التقرير:', 'Report language:')), const SizedBox(width: 8),
            DropdownButton<String>(value: locale.locale.languageCode, items: [
              DropdownMenuItem(value: 'ar', child: Text(t('العربية', 'Arabic'))),
              DropdownMenuItem(value: 'en', child: Text(t('الإنجليزية', 'English'))),
            ], onChanged: exporting ? null : (value) {
              if (value != null) locale.setLocale(Locale(value));
            }),
            const Spacer(),
            IconButton(tooltip: t('معاينة وطباعة PDF', 'Preview and print PDF'), onPressed: exporting || records.isEmpty ? null : () => _previewPdf(matrix, daysInMonth, english: !arabic), icon: const Icon(Icons.preview_outlined)),
            IconButton(tooltip: t('تصدير PDF', 'Export PDF'), onPressed: exporting || records.isEmpty ? null : () => _exportPdf(matrix, daysInMonth, english: !arabic), icon: const Icon(Icons.picture_as_pdf_outlined)),
          ])),
          const SizedBox(height: 8),
          Expanded(child: records.isEmpty
              ? Center(child: Text(t('لا توجد سجلات حضور فعلية لهذا الشهر في البيانات المتاحة.', 'There are no attendance records for this month in the available data.')))
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SingleChildScrollView(
                    child: DataTable(
                      headingRowColor: WidgetStatePropertyAll(headerBg),
                      columnSpacing: 8,
                      horizontalMargin: 8,
                      columns: [
                        DataColumn(label: SizedBox(width: 150, child: Text(t('العامل / المشرف', 'Worker / Supervisor')))),
                        for (var day = startDay; day <= endDay; day++)
                          DataColumn(label: SizedBox(width: 42, child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(_weekday(DateTime(month.year, month.month, day), arabic), style: const TextStyle(fontSize: 9)),
                            Text('$day', style: const TextStyle(fontWeight: FontWeight.w800)),
                          ]))),
                      ],
                      rows: [
                        for (final id in visibleIds)
                          DataRow(cells: [
                            DataCell(SizedBox(width: 150, child: Tooltip(message: matrix.labelFor(id, english: !arabic), child: Text(matrix.labelFor(id, english: !arabic), overflow: TextOverflow.ellipsis)))),
                            for (var day = startDay; day <= endDay; day++)
                              DataCell(Container(
                                width: 32, height: 28,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _statusColor(statusByPersonDay['$id|$day']).withOpacity(.14),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(_statusMark(statusByPersonDay['$id|$day']), style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: _statusColor(statusByPersonDay['$id|$day']))),
                              )),
                          ]),
                      ],
                    ),
                  ),
                )),
          if (records.isNotEmpty && pages > 1) Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(tooltip: arabic ? 'السابق' : 'Previous', icon: const Icon(Icons.arrow_back),
              onPressed: currentPage > 0 ? () => setState(() => page = currentPage - 1) : null),
            Text('${currentPage + 1} / $pages'),
            IconButton(tooltip: arabic ? 'التالي' : 'Next', icon: const Icon(Icons.arrow_forward),
              onPressed: currentPage + 1 < pages ? () => setState(() => page = currentPage + 1) : null),
          ]),
          Padding(padding: const EdgeInsets.all(8), child: Text('${t('عدد السجلات', 'Records')}: ${records.length} — ${first.year}-${first.month.toString().padLeft(2, '0')}-${first.day.toString().padLeft(2, '0')}', style: Theme.of(context).textTheme.bodySmall)),
        ]),
      ),
    );
  }

  Widget _summaryTile(String label, String value, Color color) {
    return Container(
      width: 154,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withOpacity(.07),
        border: Border.all(color: color.withOpacity(.25)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600)),
        const SizedBox(height: 5),
        Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: color)),
      ]),
    );
  }

  bool _canViewAttendance(Map<String, dynamic> row, AppUser? user) {
    if (user == null) return false;
    final role = user.role;
    final rowGroup = '${row['groupId'] ?? row['groupName'] ?? ''}'.trim();
    if (role == 'worker' || role == 'group_supervisor') {
      final groupId = (user.groupId ?? '').trim();
      return groupId.isNotEmpty && rowGroup == groupId;
    }
    if (role == 'municipality_coordinator') {
      final owner = '${row['municipalityCoordinatorId'] ?? ''}'.trim();
      if (owner.isNotEmpty) return owner == user.id;
      final scope = user.scope.trim();
      if (scope.isEmpty || scope == 'assigned_only' || scope == 'all') {
        final reporter = '${row['reportedBy'] ?? row['supervisorId'] ?? row['userId'] ?? ''}'.trim();
        return reporter == user.id;
      }
      final municipality = '${row['municipalityName'] ?? row['municipality'] ?? row['municipalityId'] ?? ''}'.trim();
      return municipality.isNotEmpty && (municipality == scope || '${row['municipalityId'] ?? ''}' == scope);
    }
    if (role == 'jsc_coordinator') {
      final scope = user.scope.trim();
      if (scope.isEmpty || scope == 'all' || scope == 'assigned_only') return false;
      final council = '${row['councilName'] ?? row['councilId'] ?? ''}'.trim();
      final municipality = '${row['municipalityName'] ?? row['municipality'] ?? row['municipalityId'] ?? ''}'.trim();
      return council == scope || municipality == scope;
    }
    return role == 'donor_manager';
  }

  Future<Uint8List> _pdfBytes(MonthlyAttendanceRows matrix, int daysInMonth, {bool english = false}) async {
    final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'));
    final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
    final symbols = pw.Font.ttf(await rootBundle.load('assets/fonts/ReportSymbols.ttf'));
    final wholeMonth = periodMode == 'month';
    final firstDay = periodMode == 'second' ? 16 : 1;
    final lastDay = periodMode == 'first' ? 15 : daysInMonth;
    final days = [for (var day = firstDay; day <= lastDay; day++) day];
    final reportMonth = _monthLabel(!english);
    final calendarMonth = month;
    final pageFormat = wholeMonth ? PdfPageFormat.a3.landscape : PdfPageFormat.a4.landscape;
    const margin = 28.0;
    const headerHeight = 42.0;
    const rowHeight = 28.0;
    const weekdayDateGap = 3.0;
    const grid = PdfColor.fromInt(0xFFD3E2DF);
    const ink = PdfColor.fromInt(0xFF182D3E);
    const muted = PdfColor.fromInt(0xFF466171);
    const headerFill = PdfColor.fromInt(0xFFEDF4F3);
    const alternateFill = PdfColor.fromInt(0xFFF7FAFA);

    // The PDF table lays out cells from left to right. Reverse both the
    // columns and their widths for the Arabic report.
    List<T> visualOrder<T>(List<T> items) => english ? items : items.reversed.toList();
    final widths = visualOrder<pw.TableColumnWidth>([
      const pw.FixedColumnWidth(144),
      for (final _ in days) const pw.FlexColumnWidth(),
      const pw.FixedColumnWidth(48),
      const pw.FixedColumnWidth(48),
    ]);

    pw.Widget cell(String value, {
      bool name = false,
      bool heading = false,
      PdfColor color = ink,
    }) => pw.Container(
      constraints: pw.BoxConstraints(minHeight: heading ? headerHeight : rowHeight),
      alignment: name ? (english ? pw.Alignment.centerLeft : pw.Alignment.centerRight) : pw.Alignment.center,
      padding: pw.EdgeInsets.symmetric(horizontal: name ? 6 : 2, vertical: 4),
      child: pw.Text(value, textAlign: name ? (english ? pw.TextAlign.left : pw.TextAlign.right) : pw.TextAlign.center,
        style: pw.TextStyle(font: name && !heading && color == ink ? regular : bold, fontSize: 9, color: color)),
    );

    pw.Widget dayHeading(int day) => pw.Container(
      height: headerHeight,
      alignment: pw.Alignment.center,
      child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
        pw.Text(_weekday(DateTime(calendarMonth.year, calendarMonth.month, day), !english),
          style: pw.TextStyle(font: bold, fontSize: wholeMonth ? 7 : 8.5, color: ink)),
        pw.SizedBox(height: weekdayDateGap),
        pw.Text('${day.toString().padLeft(2, '0')}/${calendarMonth.month.toString().padLeft(2, '0')}',
          textDirection: pw.TextDirection.ltr,
          style: pw.TextStyle(font: regular, fontSize: 8, color: muted)),
      ]),
    );

    bool present(String? status) => const ['present', 'حضور', 'late', 'متأخر'].contains(status);
    bool absent(String? status) => const ['absent', 'غياب', 'excused_absence', 'unexcused_absence'].contains(status);
    int countDays(String id, bool Function(String?) matches) =>
        days.where((day) => matches(matrix.statuses['$id|$day'])).length;
    final ids = matrix.ids;
    final totalPresent = ids.fold<int>(0, (total, id) => total + countDays(id, present));
    final totalAbsent = ids.fold<int>(0, (total, id) => total + countDays(id, absent));
    final rows = [
      pw.TableRow(
        repeat: true,
        decoration: const pw.BoxDecoration(color: headerFill),
        children: visualOrder([
          cell(english ? 'Worker / Supervisor' : 'العامل / المشرف', name: true, heading: true),
          for (final day in days) dayHeading(day),
          cell(english ? 'Present days' : 'أيام الحضور', heading: true),
          cell(english ? 'Absent days' : 'أيام الغياب', heading: true),
        ]),
      ),
      for (final (index, id) in matrix.ids.indexed)
        pw.TableRow(
          decoration: pw.BoxDecoration(color: index.isOdd ? alternateFill : PdfColors.white),
          children: visualOrder([
            cell(matrix.labelFor(id, english: english), name: true,
              color: matrix.roles[id] == 'group_supervisor' ? PdfColors.teal800 : ink),
            for (final day in days)
              cell(_pdfMark(matrix.statuses['$id|$day']),
                color: _pdfColor(matrix.statuses['$id|$day'])),
            cell('${countDays(id, present)}'),
            cell('${countDays(id, absent)}'),
          ]),
        ),
    ];
    final municipalities = roster.map((row) => '${row['municipalityName'] ?? row['municipality'] ?? ''}'.trim())
        .where((value) => value.isNotEmpty).toSet();
    final councils = roster.map((row) => '${row['councilName'] ?? ''}'.trim())
        .where((value) => value.isNotEmpty).toSet();
    final projects = roster.map((row) => '${row['cycleName'] ?? row['cycleId'] ?? ''}'.trim())
        .where((value) => value.isNotEmpty).toSet();
    final prefs = await ReportBrandingStore.read(
      municipality: municipalities.length == 1 ? municipalities.single : '',
      council: councils.length == 1 ? councils.single : '',
      project: projects.length == 1 ? projects.single : '',
      allowLocalMunicipality: false, allowLocalCouncil: false);

    pw.ImageProvider? logo(String key) { final raw = prefs.getString(key); if (raw == null || raw.isEmpty) return null; try { return pw.MemoryImage(base64Decode(raw)); } catch (_) { return null; } }
    final municipalityLogo = logo('report_municipality_logo_base64');
    final councilLogo = logo('report_council_logo_base64');
    final unicefLogo = logo('report_unicef_logo_base64');
    final municipalityName = prefs.getString('report_municipality_name') ?? '';
    final councilName = prefs.getString('report_council_name') ?? '';
    final projectName = prefs.getString('report_project_name') ?? '';
    final issuedAt = DateTime.now();
    final doc = pw.Document();
    doc.addPage(pw.MultiPage(pageFormat: pageFormat, margin: const pw.EdgeInsets.all(margin), textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, theme: pw.ThemeData.withFont(base: regular, bold: bold, fontFallback: [symbols]), header: (_) => officialReportHeader(
      regular: regular, bold: bold, title: english
          ? (wholeMonth ? 'Monthly Attendance Calendar' : 'Semi-Monthly Attendance Calendar')
          : (wholeMonth ? 'التقرير الشهري للحضور والانصراف' : 'تقرير الحضور والغياب لنصف شهر'),
      issuedAt: issuedAt, english: english,
      municipality: attendanceInstitutionName(municipalityName, english: english),
      council: attendanceInstitutionName(councilName, english: english),
      showAllInstitutionNames: true,
        municipalityLogo: municipalityLogo, councilLogo: councilLogo, unicefLogo: unicefLogo,
      details: [
        if (projectName.isNotEmpty) '${english ? 'Cycle' : 'الدورة'}: ${attendanceCycleName(projectName, english: english)}',
        '$reportMonth • $firstDay–$lastDay',
      ],
    ),
    footer: (context) => officialReportFooter(context, font: regular, english: english,
      note: english
          ? '✓: Present  •  x: Absent  •  !: Conflict  •  —: No entry'
          : '✓: حضور  •  x: غياب  •  !: تعارض  •  —: لا يوجد تسجيل'),
    build: (_) => [
      pw.Row(children: [
        pw.Expanded(child: cell(english ? 'Total present: $totalPresent' : 'إجمالي الحضور: $totalPresent', heading: true, color: PdfColors.green800)),
        pw.Expanded(child: cell(english ? 'Total absent: $totalAbsent' : 'إجمالي الغياب: $totalAbsent', heading: true, color: PdfColors.red800)),
      ]),
      pw.Table(
        border: pw.TableBorder.all(color: grid, width: .45),
        columnWidths: {for (var i = 0; i < widths.length; i++) i: widths[i]},
        children: rows,
      ),
      pw.NewPage(freeSpace: 70),
      officialReportSignatures(font: bold, english: english, roles: english
        ? const ['Group supervisor', 'Municipal coordinator', 'Services council coordinator', 'UNICEF director']
        : attendanceSignatureRoles),
    ]));
    return Uint8List.fromList(await doc.save());
  }
  Future<void> _previewPdf(MonthlyAttendanceRows matrix, int days, {required bool english}) async {
    setState(() => exporting = true);
    try { final bytes = await _pdfBytes(matrix, days, english: english); if (!mounted) return; await Printing.layoutPdf(onLayout: (_) async => bytes); }
    catch (_) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(english ? 'Unable to preview the report.' : 'تعذرت معاينة التقرير.'))); }
    finally { if (mounted) setState(() => exporting = false); }
  }
  Future<void> _exportPdf(MonthlyAttendanceRows matrix, int days, {required bool english}) async {
    setState(() => exporting = true);
    try { final bytes = await _pdfBytes(matrix, days, english: english); final path = await savePdfBytes(bytes, '${periodMode}_attendance_${month.year}_${month.month.toString().padLeft(2,'0')}_${english ? 'en' : 'ar'}.pdf'); if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(path == null
      ? (english ? 'Unable to save the PDF.' : 'تعذر حفظ PDF')
      : (english ? 'PDF created: $path' : 'تم إنشاء PDF: $path')))); }
    catch (_) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(english ? 'Unable to export the report.' : 'تعذر تصدير التقرير.'))); }
    finally { if (mounted) setState(() => exporting = false); }
  }
  String _monthLabel(bool arabic) {
    const ar = ['يناير','فبراير','مارس','أبريل','مايو','يونيو','يوليو','أغسطس','سبتمبر','أكتوبر','نوفمبر','ديسمبر'];
    const en = ['January','February','March','April','May','June','July','August','September','October','November','December'];
    return '${(arabic ? ar : en)[month.month - 1]} ${month.year}';
  }
  String _weekday(DateTime date, bool arabic) {
    const ar = ['الاثنين','الثلاثاء','الأربعاء','الخميس','الجمعة','السبت','الأحد'];
    const en = ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
    return (arabic ? ar : en)[date.weekday - 1];
  }
  String _pdfMark(String? status) => switch (status) {
    'present' || 'حضور' || 'late' || 'متأخر' => attendancePresentMark,
    'absent' || 'غياب' || 'excused_absence' || 'unexcused_absence' => attendanceAbsentMark,
    'conflict' => '!',
    _ => '—',
  };
  PdfColor _pdfColor(String? s) { if (_pdfMark(s) == attendancePresentMark) return PdfColors.green700; if (_pdfMark(s) == attendanceAbsentMark) return PdfColors.red700; return PdfColors.grey600; }

  Widget _legend(String text, Color color) => Row(mainAxisSize: MainAxisSize.min, children: [Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)), const SizedBox(width: 4), Text(text, style: const TextStyle(fontSize: 11))]);
  Color _statusColor(String? s) {
    if (s == 'present' || s == 'حضور') return Colors.green;
    if (s == 'absent' || s == 'غياب' || s == 'excused_absence' || s == 'unexcused_absence') return Colors.red;
    return Colors.grey;
  }
  String _statusMark(String? s) {
    if (s == 'conflict') return '!';
    if (s == 'present' || s == 'حضور') return '✓';
    if (s == 'absent' || s == 'غياب') return attendanceAbsentMark;
    if (s == 'excused_absence') return 'م';
    if (s == 'unexcused_absence') return 'غ';
    return '—';
  }
}

@visibleForTesting
Future<Uint8List> renderMonthlyAttendanceFixture({
  required DateTime month,
  bool english = false,
  required List<Map<String, dynamic>> roster,
  required List<Map<String, dynamic>> records,
}) {
  final state = _MonthlyAttendanceReportScreenState()
    ..month = month
    ..roster = roster;
  return state._pdfBytes(MonthlyAttendanceRows(roster, records),
    DateUtils.getDaysInMonth(month.year, month.month), english: english);
}
