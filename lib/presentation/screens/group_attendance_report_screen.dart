import '../../core/services/official_report_footer.dart';
import '../../core/services/attendance_report_display.dart';
import '../../core/services/official_report_header.dart';
import '../../core/services/report_theme.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../../core/services/report_branding_store.dart';

import '../../core/models/core_models.dart';
import '../../core/localization.dart';
import '../../core/services/auth_service.dart';
import '../../core/services/data_service.dart';
import '../../core/services/pdf_file_saver.dart';
import '../widgets/app_design.dart';

/// Group attendance for the selected reporting period.
class GroupAttendanceReportScreen extends StatefulWidget {
  const GroupAttendanceReportScreen({super.key});

  @override
  State<GroupAttendanceReportScreen> createState() => _GroupAttendanceReportScreenState();
}

class _GroupAttendanceReportScreenState extends State<GroupAttendanceReportScreen> {
  DateTime start = DateTime.now().subtract(const Duration(days: 6));
  int periodDays = 7;
  String? groupId;
  List<Map<String, dynamic>> roster = [];
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _loadRoster();
  }

  Future<void> _loadRoster() async {
    final actor = context.read<AuthService>().currentUser;
    if (actor == null || Firebase.apps.isEmpty) return;
    try {
      final people = <Map<String, dynamic>>[];
      for (final role in ['group_supervisor', 'worker', 'worker_with_cart']) {
        Query<Map<String, dynamic>> query = FirebaseFirestore.instance
            .collection('users').where('role', isEqualTo: role).limit(1500);
        if (actor.role == 'municipality_coordinator') {
          query = query.where('municipalityCoordinatorId', isEqualTo: actor.id);
        } else if (actor.role == 'group_supervisor' || actor.role == 'worker') {
          if ((actor.groupId ?? '').isEmpty) return;
          query = query.where('groupId', isEqualTo: actor.groupId);
        } else if (actor.role != 'donor_manager' && actor.role != 'jsc_coordinator') {
          return;
        }
        for (final doc in (await query.get()).docs) {
          final person = doc.data();
          if (person['isActive'] == false) continue;
          if (actor.role == 'jsc_coordinator') {
            final council = '${person['councilName'] ?? person['councilId'] ?? ''}';
            final municipality = '${person['municipalityName'] ?? person['municipality'] ?? ''}';
            if (actor.scope.isEmpty || actor.scope == 'all' ||
                actor.scope == 'assigned_only' ||
                (council != actor.scope && municipality != actor.scope)) continue;
          }
          people.add({'id': doc.id, ...person, 'role': role});
        }
      }
      if (mounted) setState(() => roster = people);
    } catch (_) {
      // Cached attendance remains visible when the roster cannot be fetched.
    }
  }

  DateTime? _date(dynamic raw) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    return DateTime.tryParse('${raw ?? ''}');
  }

  bool _visible(Map<String, dynamic> row, AppUser actor) {
    final id = '${row['groupId'] ?? ''}'.trim();
    if (id.isEmpty) return false;
    if (actor.role == 'worker' || actor.role == 'group_supervisor') {
      return id == actor.groupId;
    }
    if (actor.role == 'municipality_coordinator') {
      final owner = '${row['municipalityCoordinatorId'] ?? ''}'.trim();
      return owner == actor.id || (owner.isEmpty && actor.scope.isNotEmpty &&
          actor.scope != 'all' && actor.scope != 'assigned_only' &&
          '${row['municipalityName'] ?? row['municipality'] ?? ''}' == actor.scope);
    }
    if (actor.role == 'jsc_coordinator') {
      return actor.scope.isNotEmpty && actor.scope != 'all' &&
          actor.scope != 'assigned_only' &&
          ('${row['councilName'] ?? row['councilId'] ?? ''}' == actor.scope ||
           '${row['municipalityName'] ?? row['municipality'] ?? ''}' == actor.scope);
    }
    return actor.role == 'donor_manager';
  }

  String _group(Map<String, dynamic> row) => '${row['groupId'] ?? ''}'.trim();
  String _name(Map<String, dynamic> row) => '${row['name'] ?? row['workerName'] ?? row['username'] ?? ''}'.trim();
  String _personId(Map<String, dynamic> row) => '${row['workerId'] ?? row['id'] ?? ''}'.trim();

  @override
  Widget build(BuildContext context) {
    final english = !context.watch<LocaleController>().isArabic;
    String t(String ar, String en) => english ? en : ar;
    final actor = context.watch<AuthService>().currentUser;
    final end = DateTime(start.year, start.month, start.day + periodDays - 1);
    final endExclusive = DateTime(end.year, end.month, end.day + 1);
    final operations = context.watch<DataService>().operations;
    final visibleRoster = actor == null ? <Map<String, dynamic>>[] : roster.where((r) => _visible(r, actor)).toList();
    final records = actor == null ? <Map<String, dynamic>>[] : operations.where((r) {
      if (r['_entity'] != 'attendance' || r['isDeleted'] == true || !_visible(r, actor)) return false;
      final day = _date(r['date'] ?? r['createdAt'] ?? r['timestamp']);
      return day != null && !day.isBefore(DateTime(start.year, start.month, start.day)) &&
          day.isBefore(endExclusive);
    }).toList();
    final groups = <String, String>{};
    for (final r in [...visibleRoster, ...records]) {
      final id = _group(r);
      if (id.isNotEmpty) groups[id] = '${r['groupName'] ?? id}'.trim();
    }
    final selected = groupId != null && groups.containsKey(groupId) ? groupId :
        (actor?.role == 'group_supervisor' || actor?.role == 'worker') && groups.containsKey(actor?.groupId)
            ? actor!.groupId : (groups.length == 1 ? groups.keys.first : null);
    final people = <String, Map<String, dynamic>>{};
    for (final r in visibleRoster.where((r) => _group(r) == selected)) {
      final id = '${r['id'] ?? ''}'.trim();
      if (id.isNotEmpty) people[id] = r;
    }
    final relevant = records.where((r) => _group(r) == selected).toList();
    for (final r in relevant) {
      final id = _personId(r);
      if (id.isNotEmpty) people.putIfAbsent(id, () => r);
    }
    final persons = people.entries.toList()..sort((a, b) {
      final aSupervisor = '${a.value['role'] ?? a.value['workerRole'] ?? ''}' == 'group_supervisor';
      final bSupervisor = '${b.value['role'] ?? b.value['workerRole'] ?? ''}' == 'group_supervisor';
      if (aSupervisor != bSupervisor) return aSupervisor ? -1 : 1;
      return _name(a.value).compareTo(_name(b.value));
    });
    final statuses = <String, String>{};
    for (final r in relevant) {
      final day = _date(r['date'] ?? r['createdAt'] ?? r['timestamp']);
      if (day == null || _personId(r).isEmpty) continue;
      statuses['${_personId(r)}|${DateFormat('yyyy-MM-dd').format(day)}'] = '${r['status'] ?? ''}';
    }
    final metadata = [...visibleRoster, ...relevant].where((r) => _group(r) == selected).toList();
    String firstValue(List<String> fields) {
      for (final row in metadata) {
        for (final field in fields) {
          final value = '${row[field] ?? ''}'.trim();
          if (value.isNotEmpty) return value;
        }
      }
      return '';
    }
    return Scaffold(
      appBar: AppBar(title: Text(t('كشف حضور وانصراف المجموعة', 'Group Attendance and Clock-out'))),
      body: Directionality(textDirection: english ? ui.TextDirection.ltr : ui.TextDirection.rtl, child: ListView(
        padding: const EdgeInsets.all(16), children: [
          Text(t('اختر المجموعة وبداية فترة التقرير. تُعرض السجلات الفعلية؛ الشرطة في الكشف تعني عدم وجود تسجيل.', 'Select a group and start date. A dash indicates no attendance entry.')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: selected,
            decoration: InputDecoration(labelText: t('المجموعة', 'Group'), border: const OutlineInputBorder()),
            items: groups.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
            onChanged: busy ? null : (value) => setState(() => groupId = value),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            value: periodDays,
            decoration: InputDecoration(labelText: t('مدة الكشف', 'Report period'), border: const OutlineInputBorder()),
            items: [
              DropdownMenuItem(value: 7, child: Text(t('أسبوع — ٧ أيام', 'One week (7 days)'))),
              DropdownMenuItem(value: 20, child: Text(t('٢٠ يومًا', '20 days'))),
            ],
            onChanged: busy ? null : (value) {
              if (value != null) setState(() => periodDays = value);
            },
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: busy ? null : () async {
            final picked = await showDatePicker(context: context, initialDate: start,
                firstDate: DateTime(2020), lastDate: DateTime(2100));
            if (picked != null && mounted) setState(() => start = picked);
          }, icon: const Icon(Icons.date_range),
          label: Text('${DateFormat('yyyy-MM-dd').format(start)} - ${DateFormat('yyyy-MM-dd').format(end)}')),
          const SizedBox(height: 12),
          Text('${t('الأفراد', 'Personnel')}: ${persons.length} • ${t('السجلات', 'Records')}: ${relevant.length}'),
          if (selected == null) Padding(padding: const EdgeInsets.all(12), child: Text(t('اختر مجموعة لعرض التقرير.', 'Select a group to view its report.'))),
          if (selected != null && relevant.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(t('لا توجد سجلات حضور لهذه المجموعة في الفترة المحددة.', 'No attendance records for this group in the selected period.'))),
          FilledButton.icon(
            onPressed: busy || selected == null || relevant.isEmpty ? null : () async {
              setState(() => busy = true);
              try {
                final pdf = await _buildPdf(
                  persons: persons, statuses: statuses, group: groups[selected] ?? selected!,
                  periodStart: start, dayCount: periodDays, english: english,
                  municipality: firstValue(['municipalityName', 'municipality']),
                  council: firstValue(['councilName']),
                  cycle: firstValue(['cycleName', 'cycleId', 'cycle']),
                );
                if (!context.mounted) return;
                await Printing.layoutPdf(onLayout: (_) async => pdf);
              } catch (_) {
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('تعذرت معاينة التقرير.', 'Unable to preview the report.'))));
              } finally { if (mounted) setState(() => busy = false); }
            }, icon: const Icon(Icons.preview), label: Text(t('معاينة وطباعة PDF', 'Preview and print PDF')),
          ),
          FilledButton.tonalIcon(
            onPressed: busy || selected == null || relevant.isEmpty ? null : () async {
              setState(() => busy = true);
              try {
                final pdf = await _buildPdf(
                  persons: persons, statuses: statuses, group: groups[selected] ?? selected!,
                  periodStart: start, dayCount: periodDays, english: english,
                  municipality: firstValue(['municipalityName', 'municipality']),
                  council: firstValue(['councilName']),
                  cycle: firstValue(['cycleName', 'cycleId', 'cycle']),
                );
                final path = await savePdfBytes(pdf, 'group_attendance_${selected}_${DateFormat('yyyyMMdd').format(start)}.pdf');
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(path == null ? (english ? 'Unable to save the PDF.' : 'تعذر حفظ PDF') : (english ? 'PDF created: $path' : 'تم إنشاء PDF: $path'))));
              } catch (_) {
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('تعذر تصدير التقرير.', 'Unable to export the report.'))));
              } finally { if (mounted) setState(() => busy = false); }
            }, icon: const Icon(Icons.picture_as_pdf), label: Text(t('تصدير PDF', 'Export PDF')),
          ),
        ],
      )),
    );
  }

  Future<Uint8List> _buildPdf({
    required List<MapEntry<String, Map<String, dynamic>>> persons,
    required Map<String, String> statuses,
    required String group,
    required DateTime periodStart,
    required int dayCount,
    required String municipality,
    required String council,
    required String cycle,
    required bool english,
  }) async {
    String t(String ar, String en) => english ? en : ar;
    final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'));
    final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
    final symbols = pw.Font.ttf(await rootBundle.load('assets/fonts/ReportSymbols.ttf'));
    final prefs = await ReportBrandingStore.read(municipality: attendanceInstitutionName(municipality, english: english), council: attendanceInstitutionName(council, english: english), project: cycle);
    pw.ImageProvider? logo(String key) {
      try {
        final encoded = prefs.getString(key);
        return encoded == null || encoded.isEmpty ? null : pw.MemoryImage(base64Decode(encoded));
      } catch (_) { return null; }
    }
    final municipalityLogo = logo('report_municipality_logo_base64');
    final councilLogo = logo('report_council_logo_base64');
    final unicefLogo = logo('report_unicef_logo_base64');
    final municipalityLabel = municipality.isNotEmpty ? municipality : (prefs.getString('report_municipality_name') ?? t('غير محددة', 'Unspecified'));
    final councilLabel = council.isNotEmpty ? council : (prefs.getString('report_council_name') ?? t('غير محدد', 'Unspecified'));
    final cycleLabel = cycle.isNotEmpty ? cycle : (prefs.getString('report_project_name') ?? t('غير محددة', 'Unspecified'));
    final days = List.generate(dayCount, (index) => DateTime(
      periodStart.year, periodStart.month, periodStart.day + index,
    ));
    final weekly = dayCount == 7;
    final dateKey = DateFormat('yyyy-MM-dd', 'en');
    final shortDate = DateFormat('dd/MM', 'en');
    final fullDate = DateFormat('dd/MM/yyyy', 'en');
    const weekdays = [
      'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد',
    ];

    const ink = ReportTheme.ink;
    const muted = ReportTheme.muted;
    const headerFill = ReportTheme.primarySoft;
    const alternateFill = ReportTheme.alternateRow;
    const grid = ReportTheme.line;
    const green = ReportTheme.primary;
    final margin = weekly ? 30.0 : 28.0;
    final headerHeight = weekly ? 30.0 : 42.0;
    final rowHeight = weekly ? 22.0 : 28.0;
    const weekdayDateGap = 3.0;
    const horizontalInset = 6.0;
    const nameWidth = 190.0;
    final issuedAt = DateTime.now();

    pw.Widget cell(String value, {
      bool heading = false,
      bool name = false,
      PdfColor color = ink,
    }) => pw.Container(
      // A minimum height lets long Arabic names wrap without clipping.
      constraints: pw.BoxConstraints(minHeight: heading ? headerHeight : rowHeight),
      alignment: name ? pw.Alignment.centerRight : pw.Alignment.center,
      padding: pw.EdgeInsets.symmetric(horizontal: name ? horizontalInset : 2, vertical: 4),
      child: pw.Text(value, textAlign: name ? pw.TextAlign.right : pw.TextAlign.center,
        style: pw.TextStyle(font: heading || !name ? bold : regular,
          fontSize: heading || name ? 9 : 9.5,
          color: weekly && heading ? PdfColors.white : color)),
    );

    pw.Widget dayHeading(DateTime day) => pw.Container(
      height: headerHeight,
      alignment: pw.Alignment.center,
      child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
        pw.Text((english ? const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] : weekdays)[day.weekday - 1],
          style: pw.TextStyle(font: bold, fontSize: weekly ? 9 : 7, color: weekly ? PdfColors.white : ink)),
        pw.SizedBox(height: weekdayDateGap),
        pw.Text(shortDate.format(day), textDirection: pw.TextDirection.ltr,
          style: pw.TextStyle(font: regular, fontSize: weekly ? 8 : 7, color: weekly ? PdfColors.white : muted)),
      ]),
    );

    String mark(String status) => switch (status.trim()) {
      'present' || 'حضور' || 'late' || 'متأخر' => 'ح',
      'absent' || 'غياب' || 'excused_absence' || 'unexcused_absence' => 'غ',
      'leave' || 'on_leave' || 'إجازة' || 'permission' || 'إذن خاص' => 'إ',
      'mission' || 'on_duty' || 'مهمة' => 'م',
      _ => '—',
    };

    pw.Widget statusCell(String value) {
      final color = value == 'غ' ? ReportTheme.absent : value == '—' ? muted : ink;
      if (!weekly) return cell(attendanceDisplayMark(value, english: english), color: color);
      final fill = switch (value) {
        'ح' => ReportTheme.primarySoft,
        'غ' => ReportTheme.absentSoft,
        'إ' => PdfColors.amber50,
        'م' => PdfColors.blue50,
        _ => null,
      };
      return pw.Container(color: fill, child: cell(attendanceDisplayMark(value, english: english), color: color));
    }

    final attendance = [
      for (final person in persons)
        [for (final day in days) mark(statuses['${person.key}|${dateKey.format(day)}'] ?? '')],
    ];
    // PDF tables lay out columns left to right even in an RTL report.
    // Keep the logical row in reading order and reverse it with its widths.
    List<T> visualOrder<T>(List<T> items) => english ? items : items.reversed.toList();
    final widths = visualOrder<pw.TableColumnWidth>([
      const pw.FixedColumnWidth(nameWidth),
      const pw.FixedColumnWidth(65),
      for (final _ in days) const pw.FlexColumnWidth(),
      const pw.FixedColumnWidth(76),
      if (!weekly) for (var i = 0; i < 3; i++) const pw.FixedColumnWidth(40),
    ]);

    final doc = pw.Document();
    doc.addPage(pw.MultiPage(
      pageFormat: weekly ? PdfPageFormat.a4.landscape : PdfPageFormat.a3.landscape,
      margin: pw.EdgeInsets.all(margin),
      textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
      theme: pw.ThemeData.withFont(base: regular, bold: bold, fontFallback: [symbols]),
      header: (_) => officialReportHeader(
        regular: regular, bold: bold,
        title: weekly ? t('التقرير الأسبوعي للحضور والانصراف', 'Weekly Attendance Report') : t('تقرير حضور وغياب المجموعة', 'Group Attendance Report'),
        issuedAt: issuedAt, english: english,
        municipality: attendanceInstitutionName(municipalityLabel, english: english), council: attendanceInstitutionName(councilLabel, english: english),
        municipalityLogo: municipalityLogo, councilLogo: councilLogo, unicefLogo: unicefLogo,
        showAllInstitutionNames: true,
      details: [
          '${t('المجموعة', 'Group')}: $group', '${t('الدورة', 'Cycle')}: ${attendanceCycleName(cycleLabel, english: english)}',
          '${t('الفترة', 'Period')}: ${fullDate.format(days.first)} – ${fullDate.format(days.last)}',
        ],
      ),
      footer: (context) => officialReportFooter(context, font: regular,
        note: t('✓: حضور  •  x: غياب  •  إ: إجازة/إذن  •  م: مهمة  •  —: لا يوجد تسجيل', '✓: Present  •  x: Absent  •  L: Leave  •  D: Duty  •  —: No entry')),
      build: (_) => [
        cell('${t('إجمالي الحضور', 'Total present')}: ${attendance.expand((row) => row).where((v) => v == 'ح').length}   |   ${t('إجمالي الغياب', 'Total absent')}: ${attendance.expand((row) => row).where((v) => v == 'غ').length}', heading: false),
        if (weekly) ...[
          pw.NewPage(freeSpace: 85),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: const pw.BoxDecoration(
              color: headerFill,
              border: pw.Border(bottom: pw.BorderSide(color: grid, width: .5)),
            ),
            child: pw.Text(t('مصفوفة الأسبوع', 'Weekly attendance matrix'),
              style: pw.TextStyle(font: bold, fontSize: 11, color: green)),
          ),
        ],
        pw.Table(
          border: pw.TableBorder.all(color: grid, width: .45),
          columnWidths: {for (var i = 0; i < widths.length; i++) i: widths[i]},
          children: [
            pw.TableRow(
              repeat: true,
              decoration: pw.BoxDecoration(color: weekly ? green : headerFill),
              children: visualOrder<pw.Widget>([
                cell(weekly ? t('اسم العامل', 'Worker name') : t('الاسم', 'Name'), heading: true, name: true),
                cell(t('الصفة', 'Role'), heading: true),
                for (final day in days) dayHeading(day),
                cell(t('مجموع الحضور', 'Total present'), heading: true),
                if (!weekly)
                  for (final label in [t('غياب', 'Absent'), t('إجازة', 'Leave'), t('النسبة', 'Rate')]) cell(label, heading: true),
              ]),
            ),
            for (var i = 0; i < persons.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(color: i.isOdd ? alternateFill : PdfColors.white),
                children: visualOrder<pw.Widget>([
                  cell(attendancePersonName(_name(persons[i].value), english: english, englishName: persons[i].value['nameEn']), name: true,
                    color: (persons[i].value['role'] ?? persons[i].value['workerRole']) ==
                        'group_supervisor' ? PdfColors.teal800 : ink),
                  cell(attendanceRoleLabel(persons[i].value['role'] ?? persons[i].value['workerRole'], english: english)),
                  for (final value in attendance[i]) statusCell(value),
                  cell('${attendance[i].where((value) => value == 'ح').length}'),
                  if (!weekly) ...[
                    cell('${attendance[i].where((value) => value == 'غ').length}'),
                    cell('${attendance[i].where((value) => value == 'إ').length}'),
                    cell('${(attendance[i].where((value) => value == 'ح').length * 100 / dayCount).round()}%'),
                  ],
                ]),
              ),
          ],
        ),
        if (weekly) pw.NewPage(freeSpace: 65),
        officialReportSignatures(font: bold, english: english, roles: english ? const ['Group supervisor', 'Municipal coordinator', 'Services council coordinator', 'UNICEF director'] : attendanceSignatureRoles),
      ],
    ));
    return Uint8List.fromList(await doc.save());
  }
}
