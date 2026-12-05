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

import '../../core/services/auth_service.dart';
import '../../core/localization.dart';
import '../../core/services/data_service.dart';
import '../../core/services/pdf_file_saver.dart';
import '../widgets/app_design.dart';

/// Municipality roster and its actual attendance entries for twenty days.
class MunicipalityAttendanceReportScreen extends StatefulWidget {
  const MunicipalityAttendanceReportScreen({super.key});

  @override
  State<MunicipalityAttendanceReportScreen> createState() => _MunicipalityAttendanceReportScreenState();
}

class _MunicipalityAttendanceReportScreenState extends State<MunicipalityAttendanceReportScreen> {
  DateTime start = DateTime.now().subtract(const Duration(days: 19));
  List<Map<String, dynamic>> roster = [];
  bool loading = true;
  bool busy = false;
  bool attendanceLoaded = false;
  String? loadError;

  @override
  void initState() {
    super.initState();
    _loadRoster();
  }

  String _value(Map<String, dynamic> row, List<String> keys) {
    for (final key in keys) {
      final value = '${row[key] ?? ''}'.trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  String _name(Map<String, dynamic> row) => _value(row, ['name', 'workerName', 'username']);
  bool _hasRealName(Map<String, dynamic> row) {
    final name = _name(row);
    if (name.isEmpty || name == '${row['id']}') return false;
    return !RegExp(r'^(عامل|مشرف|worker|supervisor)\s*[-#]?\s*\d+$', caseSensitive: false).hasMatch(name);
  }
  String _day(DateTime date) => DateFormat('yyyy-MM-dd').format(date);

  DateTime? _date(dynamic raw) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    return DateTime.tryParse('${raw ?? ''}');
  }

  Future<void> _loadRoster() async {
    final actor = context.read<AuthService>().currentUser;
    if (actor == null || actor.role != 'municipality_coordinator') {
      if (mounted) setState(() { loading = false; loadError = 'هذا التقرير متاح لمنسق البلدية فقط.'; });
      return;
    }
    if (Firebase.apps.isEmpty) {
      if (mounted) setState(() { loading = false; loadError = 'تعذر الاتصال بقاعدة بيانات الأسماء.'; });
      return;
    }
    if (mounted) setState(() { loading = true; attendanceLoaded = false; loadError = null; });
    try {
      final data = context.read<DataService>();
      if (!data.online) throw StateError('لا يوجد اتصال للتحقق من سجلات الفترة.');
      final people = <Map<String, dynamic>>[];
      for (final role in ['group_supervisor', 'worker', 'worker_with_cart']) {
        final query = await FirebaseFirestore.instance.collection('users')
            .where('role', isEqualTo: role)
            .where('municipalityCoordinatorId', isEqualTo: actor.id)
            .limit(1500).get();
        for (final doc in query.docs) {
          final data = doc.data();
          if (data['isActive'] == false) continue;
          people.add({...data, 'id': doc.id, 'reportRole': role});
        }
      }
      final previousRefresh = data.lastDataRefresh;
      await data.refreshOperations(limit: 10000);
      if (data.operationsCapped || data.lastDataRefresh == previousRefresh) {
        throw StateError('تعذر التأكد من اكتمال سجلات الحضور.');
      }
      if (mounted) setState(() { roster = people; attendanceLoaded = true; loading = false; });
    } catch (_) {
      if (mounted) setState(() {
        roster = [];
        loading = false;
        loadError = 'تعذر تحميل الأسماء أو سجلات الحضور كاملة. تحقق من الاتصال والصلاحية ثم أعد المحاولة.';
      });
    }
  }

  String _kind(String status) {
    if (['present', 'حضور', 'late', 'متأخر'].contains(status)) return 'ح';
    if (['absent', 'غياب', 'excused_absence', 'unexcused_absence'].contains(status)) return 'غ';
    if (['leave', 'on_leave', 'إجازة', 'permission', 'إذن خاص'].contains(status)) return 'إ';
    if (['mission', 'on_duty', 'external_task', 'مهمة', 'مهمة خارج المجموعة'].contains(status)) return 'م';
    return '—';
  }

  @override
  Widget build(BuildContext context) {
    final english = !context.watch<LocaleController>().isArabic;
    String t(String ar, String en) => english ? en : ar;
    final actor = context.watch<AuthService>().currentUser;
    final operations = context.watch<DataService>().operations;
    final end = start.add(const Duration(days: 19));
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final person in roster) {
      final group = _value(person, ['groupId']);
      if (group.isNotEmpty) groups.putIfAbsent(group, () => []).add(person);
    }
    final ids = roster.map((p) => '${p['id']}').toSet();
    final entries = <String, String>{};
    for (final row in operations) {
      if (row['_entity'] != 'attendance' || row['isDeleted'] == true) continue;
      final id = _value(row, ['workerId']);
      if (!ids.contains(id)) continue;
      final date = _date(row['date'] ?? row['createdAt'] ?? row['timestamp']);
      if (date == null || date.isBefore(DateTime(start.year, start.month, start.day)) ||
          !date.isBefore(DateTime(end.year, end.month, end.day + 1))) continue;
      entries['$id|${_day(date)}'] = _kind(_value(row, ['status']));
    }
    final missingNames = roster.where((p) => !_hasRealName(p)).length;
    final missingGroups = roster.length - groups.values.fold<int>(0, (sum, people) => sum + people.length);
    final ready = actor?.role == 'municipality_coordinator' && attendanceLoaded && !loading && loadError == null &&
        roster.isNotEmpty && groups.isNotEmpty && missingNames == 0 && missingGroups == 0 && entries.isNotEmpty;
    return Directionality(textDirection: english ? ui.TextDirection.ltr : ui.TextDirection.rtl, child: Scaffold(
      appBar: AppBar(title: Text(t('حضور وغياب البلدية - 20 يومًا', 'Municipality Attendance — 20 days'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(t('ملخص البلدية ثم كشف مستقل لكل مجموعة، يشمل المشرفين والعمال بأسمائهم المسجلة.', 'Municipality totals followed by each group\'s attendance records.')),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: busy ? null : () async {
            final picked = await showDatePicker(context: context, initialDate: start,
                firstDate: DateTime(2020), lastDate: DateTime(2100));
            if (picked != null && mounted) setState(() => start = picked);
          },
          icon: const Icon(Icons.date_range),
          label: Text('${_day(start)} — ${_day(end)}'),
        ),
        const SizedBox(height: 12),
        Text('${t('المجموعات', 'Groups')}: ${groups.length} • ${t('الأفراد', 'Personnel')}: ${roster.length} • ${t('تسجيلات الفترة', 'Entries in period')}: ${entries.length}'),
        if (loading) const LinearProgressIndicator(),
        if (loadError != null) Text(switch (loadError!) { 'هذا التقرير متاح لمنسق البلدية فقط.' => t('هذا التقرير متاح لمنسق البلدية فقط.', 'This report is available to the municipality coordinator.'), 'تعذر الاتصال بقاعدة بيانات الأسماء.' => t('تعذر الاتصال بقاعدة بيانات الأسماء.', 'Unable to connect to the roster database.'), 'تعذر تحميل الأسماء أو سجلات الحضور كاملة. تحقق من الاتصال والصلاحية ثم أعد المحاولة.' => t('تعذر تحميل الأسماء أو سجلات الحضور كاملة. تحقق من الاتصال والصلاحية ثم أعد المحاولة.', 'Unable to load the complete roster or attendance. Check your connection and access, then try again.'), _ => loadError!, }, style: const TextStyle(color: Colors.red)),
        if (!loading && loadError == null && roster.isEmpty) Text(t('لا توجد أسماء مسجلة لهذه البلدية.', 'No roster entries for this municipality.')),
        if (missingNames > 0) Text(t('يوجد $missingNames فردًا بلا اسم فعلي أو باسم تجريبي. أكمل الأسماء قبل التصدير.', '$missingNames people have missing or placeholder names. Complete the names before export.')),
        if (missingGroups > 0) Text(t('يوجد $missingGroups فردًا بلا مجموعة. أكمل المجموعة قبل التصدير.', '$missingGroups people have no group. Assign a group before export.')),
        if (!loading && roster.isNotEmpty && entries.isEmpty) Text(t('لا توجد سجلات حضور في الفترة المختارة.', 'No attendance records in the selected period.')),
        TextButton.icon(onPressed: busy || loading ? null : _loadRoster,
            icon: const Icon(Icons.refresh), label: Text(t('تحديث الأسماء', 'Refresh roster'))),
        FilledButton.icon(onPressed: !ready || busy ? null : () => _produce(groups, entries, preview: true, english: english),
            icon: const Icon(Icons.preview), label: Text(t('معاينة وطباعة PDF', 'Preview and print PDF'))),
        FilledButton.tonalIcon(onPressed: !ready || busy ? null : () => _produce(groups, entries, preview: false, english: english),
            icon: const Icon(Icons.picture_as_pdf), label: Text(t('تصدير PDF', 'Export PDF'))),
      ]),
    ));
  }

  Future<void> _produce(Map<String, List<Map<String, dynamic>>> groups,
      Map<String, String> entries, {required bool preview, required bool english}) async {
    setState(() => busy = true);
    try {
      final bytes = await _pdf(groups, entries, english: english);
      if (preview) {
        if (mounted) await Printing.layoutPdf(onLayout: (_) async => bytes);
      } else {
        final path = await savePdfBytes(bytes, 'municipality_attendance_${_day(start)}.pdf');
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(path == null ? (english ? 'Unable to save the PDF.' : 'تعذر حفظ PDF') : (english ? 'PDF created: $path' : 'تم إنشاء PDF: $path'))));
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(english ? 'Unable to generate the report.' : 'تعذر إنشاء التقرير.')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<Uint8List> _pdf(Map<String, List<Map<String, dynamic>>> groups,
      Map<String, String> entries, {required bool english}) async {
    String t(String ar, String en) => english ? en : ar;
    final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'));
    final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
    final symbols = pw.Font.ttf(await rootBundle.load('assets/fonts/ReportSymbols.ttf'));
    final prefs = await ReportBrandingStore.read(municipality: _value(roster.first, ['municipalityName', 'municipality']), council: _value(roster.first, ['councilName']));
    pw.ImageProvider? logo(String key) {
      try {
        final raw = prefs.getString(key);
        return raw == null || raw.isEmpty ? null : pw.MemoryImage(base64Decode(raw));
      } catch (_) { return null; }
    }
    final municipality = _value(roster.first, ['municipalityName', 'municipality']).isNotEmpty
        ? _value(roster.first, ['municipalityName', 'municipality'])
        : prefs.getString('report_municipality_name') ?? t('البلدية', 'Municipality');
    final council = _value(roster.first, ['councilName']).isNotEmpty
        ? _value(roster.first, ['councilName']) : prefs.getString('report_council_name') ?? t('المجلس', 'Services Council');
    final cycle = _value(roster.first, ['cycleName', 'cycleId', 'cycle']).isNotEmpty
        ? _value(roster.first, ['cycleName', 'cycleId', 'cycle'])
        : prefs.getString('report_project_name') ?? t('غير محددة', 'Unspecified');
    final logos = [logo('report_municipality_logo_base64'), logo('report_council_logo_base64'), logo('report_unicef_logo_base64')];
    final days = List.generate(20, (i) => start.add(Duration(days: i)));
    String mark(Map<String, dynamic> person, DateTime day) => entries['${person['id']}|${_day(day)}'] ?? '—';
    int count(List<Map<String, dynamic>> people, String kind) => people.fold(0,
        (sum, p) => sum + days.where((day) => mark(p, day) == kind).length);
    pw.Widget txt(String value, {bool strong = false, double size = 8, PdfColor color = ReportTheme.ink}) =>
        pw.Text(value, textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
            style: pw.TextStyle(font: strong ? bold : regular, fontSize: size, color: color));
    pw.Widget cell(String value, {bool strong = false, PdfColor color = ReportTheme.ink}) =>
        pw.Container(alignment: pw.Alignment.center, height: 28,
            padding: const pw.EdgeInsets.symmetric(horizontal: 3), child: txt(value, strong: strong, size: 7.5, color: color));
    const weekdays = ['الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];
    pw.Widget dayHeading(DateTime day) => pw.Container(
        height: 38, alignment: pw.Alignment.center,
        color: day.weekday == DateTime.friday ? ReportTheme.primaryStrong : ReportTheme.primary,
        child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
          txt((english ? const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] : weekdays)[day.weekday - 1], strong: true, size: 6.1, color: PdfColors.white),
          pw.SizedBox(height: 2),
          txt('${day.day}/${day.month}', strong: true, size: 7.4, color: PdfColors.white),
        ]));
    pw.Widget attendanceCell(String value, DateTime day) {
      final background = switch (value) {
        'ح' => ReportTheme.primarySoft,
        'غ' => ReportTheme.absentSoft,
        'إ' => PdfColors.orange50,
        'م' => PdfColors.purple50,
        _ => day.weekday == DateTime.friday ? ReportTheme.primarySoft : PdfColors.white,
      };
      final color = switch (value) {
        'ح' => ReportTheme.primary,
        'غ' => ReportTheme.absent,
        'إ' => PdfColors.orange800,
        'م' => PdfColors.purple700,
        _ => ReportTheme.muted,
      };
      return pw.Container(height: 28, alignment: pw.Alignment.center, color: background,
          child: txt(attendanceDisplayMark(value, english: english), size: 8, strong: value != '—', color: color));
    }
    final issuedAt = DateTime.now();
    pw.Widget heading(String title) => officialReportHeader(
      regular: regular, bold: bold, title: title, issuedAt: issuedAt, english: english,
      municipality: attendanceInstitutionName(municipality, english: english), council: attendanceInstitutionName(council, english: english),
        municipalityLogo: logos[0], councilLogo: logos[1], unicefLogo: logos[2],
      showAllInstitutionNames: true,
      details: ['${t('الدورة', 'Cycle')}: ${attendanceCycleName(cycle, english: english)}', '${t('الفترة', 'Period')}: ${_day(start)} – ${_day(days.last)}'],
    );
    pw.Widget footer(pw.Context context) => officialReportFooter(context,
      font: regular, english: english, note: t('✓: حضور  •  x: غياب  •  إ: إجازة/إذن  •  م: مهمة  •  —: لا يوجد تسجيل', '✓: Present  •  x: Absent  •  L: Leave  •  D: Duty  •  —: No entry'));
    final doc = pw.Document();
    final sorted = groups.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final all = sorted.expand((e) => e.value).toList();
    doc.addPage(pw.MultiPage(pageFormat: PdfPageFormat.a3.landscape,
        margin: const pw.EdgeInsets.all(26), textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: regular, bold: bold, fontFallback: [symbols]),
        header: (_) => heading(t('تقرير حضور وغياب البلدية', 'Municipality Attendance Report')), footer: footer,
        build: (_) => [
          pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Row(children: [
            for (final metric in [
              ('المجموعات', '${sorted.length}'), ('الأفراد', '${all.length}'),
              ('حضور', '${count(all, 'ح')}'), ('غياب', '${count(all, 'غ')}'),
              ('إجازة', '${count(all, 'إ')}'), ('مهمة', '${count(all, 'م')}')
            ]) pw.Expanded(child: pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              margin: const pw.EdgeInsets.only(left: 7),
              decoration: pw.BoxDecoration(color: ReportTheme.primarySoft,
                  borderRadius: pw.BorderRadius.circular(8)),
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                txt(metric.$1, size: 8, color: ReportTheme.primary),
                pw.SizedBox(height: 3), txt(metric.$2, strong: true, size: 18),
              ]),
            )),
          ])),
          pw.SizedBox(height: 18),
          txt(t('ملخص المجموعات', 'Group totals'), strong: true, size: 12),
          pw.SizedBox(height: 8),
          pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Table(
            border: pw.TableBorder.all(color: ReportTheme.line, width: .5), children: [
              pw.TableRow(decoration: const pw.BoxDecoration(color: ReportTheme.primary),
                  children: [for (final h in [t('المجموعة', 'Group'), t('المشرف', 'Supervisor'), t('العمال', 'Workers'), t('حضور', 'Present'), t('غياب', 'Absent'), t('إجازة', 'Leave'), t('مهمة', 'Duty'), t('بدون تسجيل', 'No entry')])
                    cell(h, strong: true, color: PdfColors.white)]),
              for (final group in sorted) pw.TableRow(children: [
                cell(_value(group.value.first, ['groupName']).isNotEmpty
                    ? _value(group.value.first, ['groupName']) : group.key),
                cell(group.value.where((p) => p['reportRole'] == 'group_supervisor').map((person) => attendancePersonName(_name(person), english: english, englishName: person['nameEn'])).join(english ? ', ' : '، ')),
                cell('${group.value.where((p) => p['reportRole'] != 'group_supervisor').length}'),
                for (final kind in ['ح', 'غ', 'إ', 'م', '—']) cell('${count(group.value, kind)}'),
              ]),
            ])),
          pw.SizedBox(height: 18),
          pw.Container(padding: const pw.EdgeInsets.all(13),
              decoration: pw.BoxDecoration(color: ReportTheme.primarySoft,
                  borderRadius: pw.BorderRadius.circular(8)),
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                txt(t('طريقة قراءة الكشف', 'How to read the report'), strong: true, size: 10),
                pw.SizedBox(height: 5),
                txt(t('تُعرض أيام الفترة من اليمين إلى اليسار. اسم اليوم فوق التاريخ. تشير الشرطة إلى عدم وجود تسجيل، ولا تُحسب غيابًا.', 'Dates run from left to right with the weekday above each date. A dash indicates an unrecorded day.'), size: 9),
                pw.SizedBox(height: 3),
                txt(t('الصف المظلل للمشرف؛ وتعرض الصفحات التالية الأسماء المسجلة في كل مجموعة على حدة.', 'Shaded rows identify supervisors. The following pages list the registered people in each group.'), size: 9),
              ])),
          officialReportSignatures(font: bold, english: english, roles: english ? const ['Group supervisor', 'Municipal coordinator', 'Services council coordinator', 'UNICEF director'] : attendanceSignatureRoles),
        ]));
    for (final group in sorted) {
      final people = [...group.value]..sort((a, b) {
        if (a['reportRole'] != b['reportRole']) return a['reportRole'] == 'group_supervisor' ? -1 : 1;
        return _name(a).compareTo(_name(b));
      });
      final name = _value(people.first, ['groupName']).isNotEmpty ? _value(people.first, ['groupName']) : group.key;
      doc.addPage(pw.MultiPage(pageFormat: PdfPageFormat.a3.landscape,
          margin: const pw.EdgeInsets.all(26), textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
          theme: pw.ThemeData.withFont(base: regular, bold: bold, fontFallback: [symbols]),
          header: (_) => heading('${t('كشف المجموعة', 'Group report')}: $name'), footer: footer,
          build: (_) => [
            pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Row(children: [
              pw.Expanded(child: txt('${t('المشرف', 'Supervisor')}: ${people.where((p) => p['reportRole'] == 'group_supervisor').map((person) => attendancePersonName(_name(person), english: english, englishName: person['nameEn'])).join(english ? ', ' : '، ')}', strong: true, size: 10)),
              txt('${people.where((p) => p['reportRole'] != 'group_supervisor').length} ${t('عاملًا   |   20 يومًا','workers   |   20 days')}', size: 9),
            ])),
            pw.SizedBox(height: 9),
            pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Table(
              border: pw.TableBorder.all(color: ReportTheme.line, width: .5),
              columnWidths: {0: const pw.FixedColumnWidth(28), 1: const pw.FixedColumnWidth(160),
                2: const pw.FixedColumnWidth(52), for (var i = 3; i < 23; i++) i: const pw.FixedColumnWidth(34),
                for (var i = 23; i < 28; i++) i: const pw.FixedColumnWidth(40)},
              children: [
                pw.TableRow(decoration: const pw.BoxDecoration(color: ReportTheme.primary), children: [
                  for (final h in ['#', t('الاسم', 'Name'), t('الصفة', 'Role')]) cell(h, strong: true, color: PdfColors.white),
                  for (final day in days) dayHeading(day),
                  for (final h in [t('حضور', 'Present'), t('غياب', 'Absent'), t('إجازة', 'Leave'), t('مهمة', 'Duty'), t('بدون', 'No entry')]) cell(h, strong: true, color: PdfColors.white),
                ]),
                for (var i = 0; i < people.length; i++) pw.TableRow(
                  decoration: pw.BoxDecoration(color: people[i]['reportRole'] == 'group_supervisor'
                      ? ReportTheme.primarySoft : PdfColors.white), children: [
                    cell('${i + 1}'), cell(attendancePersonName(_name(people[i]), english: english, englishName: people[i]['nameEn']), strong: true,
                      color: people[i]['reportRole'] == 'group_supervisor' ? ReportTheme.primary : ReportTheme.ink),
                    cell(attendanceRoleLabel(people[i]['reportRole'], english: english)),
                    for (final day in days) attendanceCell(mark(people[i], day), day),
                    for (final kind in ['ح', 'غ', 'إ', 'م', '—'])
                      cell('${days.where((day) => mark(people[i], day) == kind).length}'),
                  ]),
              ])),
            officialReportSignatures(font: bold, english: english, roles: english ? const ['Group supervisor', 'Municipal coordinator', 'Services council coordinator', 'UNICEF director'] : attendanceSignatureRoles),
          ]));
    }
    return Uint8List.fromList(await doc.save());
  }
}
