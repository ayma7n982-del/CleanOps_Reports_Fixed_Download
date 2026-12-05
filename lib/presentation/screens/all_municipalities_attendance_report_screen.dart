import '../../core/services/official_report_footer.dart';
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
import '../../core/services/attendance_report_display.dart';
import '../../core/services/auth_service.dart';
import '../../core/services/data_service.dart';
import '../../core/services/pdf_file_saver.dart';
import '../widgets/app_design.dart';

class _AttendanceCounts {
  int present = 0, absent = 0, leave = 0, mission = 0, noEntry = 0;

  void add(String status) {
    switch (status) {
      case 'ح': present++; break;
      case 'غ': absent++; break;
      case 'إ': leave++; break;
      case 'م': mission++; break;
      default: noEntry++;
    }
  }

  void include(_AttendanceCounts other) {
    present += other.present;
    absent += other.absent;
    leave += other.leave;
    mission += other.mission;
    noEntry += other.noEntry;
  }
}

class _GroupSummary {
  _GroupSummary(this.name);
  final String name;
  int workers = 0, cartWorkers = 0, supervisors = 0;
  final Map<String, _AttendanceCounts> byDay = {};
  final _AttendanceCounts total = _AttendanceCounts();
}

class _MunicipalitySummary {
  _MunicipalitySummary(this.name);
  final String name;
  final Map<String, _GroupSummary> groups = {};
  final _AttendanceCounts total = _AttendanceCounts();
  int get workers => groups.values.fold(0, (sum, g) => sum + g.workers);
  int get cartWorkers => groups.values.fold(0, (sum, g) => sum + g.cartWorkers);
  int get supervisors => groups.values.fold(0, (sum, g) => sum + g.supervisors);
}

/// Aggregate attendance for the municipalities visible to a council or donor.
/// No individual names or worker identifiers are written to the PDF.
class AllMunicipalitiesAttendanceReportScreen extends StatefulWidget {
  const AllMunicipalitiesAttendanceReportScreen({super.key});

  @override
  State<AllMunicipalitiesAttendanceReportScreen> createState() =>
      _AllMunicipalitiesAttendanceReportScreenState();
}

class _AllMunicipalitiesAttendanceReportScreenState
    extends State<AllMunicipalitiesAttendanceReportScreen> {
  DateTime start = DateTime.now().subtract(const Duration(days: 19));
  List<Map<String, dynamic>> roster = [];
  bool loading = true, ready = false, busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _value(Map<String, dynamic> row, List<String> fields) {
    for (final field in fields) {
      final value = '${row[field] ?? ''}'.trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  String _day(DateTime date) => DateFormat('yyyy-MM-dd').format(date);

  DateTime? _date(dynamic raw) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    return DateTime.tryParse('${raw ?? ''}');
  }

  bool _visible(Map<String, dynamic> person, AppUser actor) {
    if (actor.role == 'donor_manager') return true;
    if (actor.role != 'jsc_coordinator') return false;
    final scope = actor.scope.trim();
    if (scope.isEmpty || scope == 'all' || scope == 'assigned_only') return false;
    return scope == _value(person, ['councilName', 'councilId']) ||
        scope == _value(person, ['municipalityName', 'municipality']);
  }

  Future<void> _load() async {
    final actor = context.read<AuthService>().currentUser;
    if (actor == null || !const ['jsc_coordinator', 'donor_manager'].contains(actor.role) ||
        !actor.can('reports', 'export')) {
      if (mounted) setState(() { loading = false; error = 'ليس لديك صلاحية تصدير التقرير الشامل.'; });
      return;
    }
    if (Firebase.apps.isEmpty) {
      if (mounted) setState(() { loading = false; error = 'تعذر الاتصال بقاعدة البيانات.'; });
      return;
    }
    setState(() { loading = true; ready = false; error = null; });
    try {
      final data = context.read<DataService>();
      if (!data.online) throw StateError('لا يوجد اتصال.');
      final people = <Map<String, dynamic>>[];
      for (final role in ['group_supervisor', 'worker', 'worker_with_cart']) {
        final snapshot = await FirebaseFirestore.instance.collection('users')
            .where('role', isEqualTo: role).limit(1500)
            .get(const GetOptions(source: Source.server));
        if (snapshot.docs.length == 1500) throw StateError('قد تكون قائمة الأفراد غير مكتملة.');
        for (final doc in snapshot.docs) {
          final person = doc.data();
          if (person['isActive'] == false || !_visible(person, actor)) continue;
          people.add({...person, 'id': doc.id, 'reportRole': role});
        }
      }
      if (people.any((p) => _value(p, ['municipalityName', 'municipality']).isEmpty ||
          _value(p, ['groupId']).isEmpty || _value(p, ['groupName']).isEmpty)) {
        throw StateError('أسماء البلديات أو المجموعات غير مكتملة.');
      }
      final previousRefresh = data.lastDataRefresh;
      await data.refreshOperations(limit: 10000);
      if (data.operationsCapped || data.lastDataRefresh == previousRefresh) {
        throw StateError('قد تكون سجلات الحضور غير مكتملة.');
      }
      if (mounted) setState(() { roster = people; ready = true; loading = false; });
    } catch (_) {
      if (mounted) setState(() {
        roster = [];
        ready = false;
        loading = false;
        error = 'تعذر تأكيد اكتمال البلديات والمجموعات والحضور. تحقق من الاتصال والبيانات ثم أعد المحاولة.';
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

  List<_MunicipalitySummary> _summaries(List<Map<String, dynamic>> operations) {
    final end = start.add(const Duration(days: 19));
    final days = List.generate(20, (i) => start.add(Duration(days: i)));
    final personIds = roster.map((p) => '${p['id']}').toSet();
    final statuses = <String, String>{};
    for (final row in operations) {
      if (row['_entity'] != 'attendance' || row['isDeleted'] == true) continue;
      final id = _value(row, ['workerId']);
      if (!personIds.contains(id)) continue;
      final date = _date(row['date'] ?? row['createdAt'] ?? row['timestamp']);
      if (date == null || date.isBefore(DateTime(start.year, start.month, start.day)) ||
          !date.isBefore(DateTime(end.year, end.month, end.day + 1))) continue;
      statuses['$id|${_day(date)}'] = _kind(_value(row, ['status']));
    }
    final cities = <String, _MunicipalitySummary>{};
    for (final person in roster) {
      final municipalityName = _value(person, ['municipalityName', 'municipality']);
      final municipalityKey = _value(person, ['municipalityCoordinatorId']).isNotEmpty
          ? _value(person, ['municipalityCoordinatorId']) : municipalityName;
      final city = cities.putIfAbsent(municipalityKey, () => _MunicipalitySummary(municipalityName));
      final groupId = _value(person, ['groupId']);
      final group = city.groups.putIfAbsent(groupId,
          () => _GroupSummary(_value(person, ['groupName'])));
      if (person['reportRole'] == 'group_supervisor') { group.supervisors++; }
      else {
        group.workers++;
        if (person['reportRole'] == 'worker_with_cart') group.cartWorkers++;
      }
      for (final day in days) {
        final key = _day(day);
        final kind = statuses['${person['id']}|$key'] ?? '—';
        group.byDay.putIfAbsent(key, _AttendanceCounts.new).add(kind);
        group.total.add(kind);
        city.total.add(kind);
      }
    }
    return cities.values.toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  @override
  Widget build(BuildContext context) {
    final english = !context.watch<LocaleController>().isArabic;
    String t(String ar, String en) => english ? en : ar;
    final actor = context.watch<AuthService>().currentUser;
    final operations = context.watch<DataService>().operations;
    final cities = ready ? _summaries(operations) : <_MunicipalitySummary>[];
    final end = start.add(const Duration(days: 19));
    return Directionality(textDirection: english ? ui.TextDirection.ltr : ui.TextDirection.rtl, child: Scaffold(
      appBar: AppBar(title: Text(t('تقرير حضور وغياب البلديات الشامل', 'All Municipalities Attendance Report'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(t('ملخص البلديات ثم كشف المجموعات والأيام. يعرض أعداد الحالات فقط من دون أسماء الأفراد.', 'Municipality totals followed by daily counts for each group.')),
        const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: busy ? null : () async {
          final picked = await showDatePicker(context: context, initialDate: start,
              firstDate: DateTime(2020), lastDate: DateTime(2100));
          if (picked != null && mounted) setState(() => start = picked);
        }, icon: const Icon(Icons.date_range), label: Text('${_day(start)} — ${_day(end)}')),
        const SizedBox(height: 12),
        Text('${t('البلديات', 'Municipalities')}: ${cities.length} • ${t('المجموعات', 'Groups')}: ${cities.fold<int>(0, (n, c) => n + c.groups.length)} • ${t('العمال', 'Workers')}: ${cities.fold<int>(0, (n, c) => n + c.workers)}'),
        if (loading) const LinearProgressIndicator(),
        if (error != null) Text(switch (error!) { 'ليس لديك صلاحية تصدير التقرير الشامل.' => t('ليس لديك صلاحية تصدير التقرير الشامل.', 'You do not have access to export the consolidated report.'), 'تعذر الاتصال بقاعدة البيانات.' => t('تعذر الاتصال بقاعدة البيانات.', 'Unable to connect to the database.'), 'تعذر تأكيد اكتمال البلديات والمجموعات والحضور. تحقق من الاتصال والبيانات ثم أعد المحاولة.' => t('تعذر تأكيد اكتمال البلديات والمجموعات والحضور. تحقق من الاتصال والبيانات ثم أعد المحاولة.', 'Unable to verify that municipalities, groups and attendance are complete. Check the connection and data.'), _ => error!, }, style: const TextStyle(color: Colors.red)),
        if (ready && cities.isEmpty) Text(t('لا توجد بلديات مسجلة ضمن نطاق الحساب.', 'No municipalities are available within this account’s scope.')),
        TextButton.icon(onPressed: busy || loading ? null : _load,
            icon: const Icon(Icons.refresh), label: Text(t('تحديث البيانات', 'Refresh data'))),
        FilledButton.icon(onPressed: !ready || cities.isEmpty || busy || actor == null ? null
            : () => _produce(cities, actor, preview: true, english: english),
            icon: const Icon(Icons.preview), label: Text(t('معاينة وطباعة PDF', 'Preview and print PDF'))),
        FilledButton.tonalIcon(onPressed: !ready || cities.isEmpty || busy || actor == null ? null
            : () => _produce(cities, actor, preview: false, english: english),
            icon: const Icon(Icons.picture_as_pdf), label: Text(t('تصدير PDF', 'Export PDF'))),
      ]),
    ));
  }

  Future<void> _produce(List<_MunicipalitySummary> cities, AppUser actor,
      {required bool preview, required bool english}) async {
    setState(() => busy = true);
    try {
      final bytes = await _pdf(cities, actor, english: english);
      if (preview) {
        if (mounted) await Printing.layoutPdf(onLayout: (_) async => bytes);
      } else {
        final path = await savePdfBytes(bytes, 'all_municipalities_attendance_${_day(start)}.pdf');
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(path == null ? (english ? 'Unable to save the PDF.' : 'تعذر حفظ PDF') : (english ? 'PDF created: $path' : 'تم إنشاء PDF: $path'))));
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(english ? 'Unable to generate the report.' : 'تعذر إنشاء التقرير.')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<Uint8List> _pdf(List<_MunicipalitySummary> cities, AppUser actor, {required bool english}) async {
    String t(String ar, String en) => english ? en : ar;
    final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'));
    final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
    final prefs = await ReportBrandingStore.read(council: actor.role == 'jsc_coordinator' ? actor.scope : '', allowLocalMunicipality: false, allowLocalCouncil: false);
    pw.ImageProvider? logo(String key) {
      try {
        final raw = prefs.getString(key);
        return raw == null || raw.isEmpty ? null : pw.MemoryImage(base64Decode(raw));
      } catch (_) { return null; }
    }
    final councilLogo = logo('report_council_logo_base64');
    final unicefLogo = logo('report_unicef_logo_base64');
    final council = actor.role == 'jsc_coordinator' ? actor.scope : t('مجالس الخدمات', 'Services Councils');
    final cycles = roster.map((p) => _value(p, ['cycleName', 'cycleId', 'cycle']))
        .where((name) => name.isNotEmpty).toSet();
    final cycle = cycles.length == 1 ? cycles.first : cycles.isEmpty
        ? prefs.getString('report_project_name') ?? t('غير محددة', 'Unspecified') : t('دورات متعددة', 'Multiple cycles');
    final days = List.generate(20, (i) => start.add(Duration(days: i)));
    const weekdays = ['الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];
    pw.Widget txt(String value, {bool strong = false, double size = 8, PdfColor color = ReportTheme.ink}) =>
        pw.Text(value, textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
            style: pw.TextStyle(font: strong ? bold : regular, fontSize: size, color: color));
    pw.Widget cell(String value, {bool strong = false, PdfColor color = ReportTheme.ink,
        PdfColor? background, double height = 29}) => pw.Container(
          height: height, alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.symmetric(horizontal: 3), color: background,
          child: txt(value, strong: strong, color: color, size: 7.5));
    pw.Widget dayHeading(DateTime day) => pw.Container(height: 38,
        alignment: pw.Alignment.center,
        color: day.weekday == DateTime.friday ? ReportTheme.primaryStrong : ReportTheme.primary,
        child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
          txt((english ? const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] : weekdays)[day.weekday - 1], strong: true, size: 6.1, color: PdfColors.white),
          pw.SizedBox(height: 2), txt('${day.day}/${day.month}', strong: true, size: 7.4, color: PdfColors.white),
        ]));
    final issuedAt = DateTime.now();
    pw.Widget header(String title) => officialReportHeader(
      regular: regular, bold: bold, title: title, issuedAt: issuedAt, english: english,
      municipality: t('البلديات', 'Municipalities'), council: attendanceInstitutionName(council, english: english),
        municipalityLogo: null, councilLogo: councilLogo, unicefLogo: unicefLogo,
      showAllInstitutionNames: true,
      details: ['${t('الدورة', 'Cycle')}: ${attendanceCycleName(cycle, english: english)}', '${t('الفترة', 'Period')}: ${_day(start)} – ${_day(days.last)}'],
    );
    pw.Widget footer(pw.Context context) => officialReportFooter(context,
      font: regular, english: english, note: t('الأعداد يومية للأفراد • ح/غ = حضور/غياب • — = لا يوجد تسجيل', 'Counts represent person-days. Daily cells show present / absent. A dash indicates no entry.'));
    pw.Widget metric(String label, String number) => pw.Expanded(child: pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        margin: const pw.EdgeInsets.only(left: 7),
        decoration: pw.BoxDecoration(color: ReportTheme.primarySoft,
            borderRadius: pw.BorderRadius.circular(8)),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          txt(label, size: 8, color: ReportTheme.primary),
          pw.SizedBox(height: 3), txt(number, strong: true, size: 18),
        ])));
    final total = _AttendanceCounts();
    for (final city in cities) { total.include(city.total); }
    final doc = pw.Document();
    doc.addPage(pw.MultiPage(pageFormat: PdfPageFormat.a3.landscape,
        margin: const pw.EdgeInsets.all(26), textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: regular, bold: bold),
        header: (_) => header(t('تقرير حضور وغياب البلديات الشامل', 'All Municipalities Attendance Report')), footer: footer,
        build: (_) => [
          pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Row(children: [
            metric(t('البلديات', 'Municipalities'), '${cities.length}'),
            metric(t('المجموعات', 'Groups'), '${cities.fold<int>(0, (n, c) => n + c.groups.length)}'),
            metric(t('العمال', 'Workers'), '${cities.fold<int>(0, (n, c) => n + c.workers)}'),
            metric(t('المشرفون', 'Supervisors'), '${cities.fold<int>(0, (n, c) => n + c.supervisors)}'),
            metric(t('حضور', 'Present'), '${total.present}'), metric(t('غياب', 'Absent'), '${total.absent}'),
          ])),
          pw.SizedBox(height: 18), txt(t('ملخص البلديات', 'Municipality totals'), strong: true, size: 12),
          pw.SizedBox(height: 8),
          pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Table(
            border: pw.TableBorder.all(color: ReportTheme.line, width: .5),
            children: [
              pw.TableRow(decoration: const pw.BoxDecoration(color: ReportTheme.primary),
                  children: [for (final h in [t('البلدية', 'Municipality'), t('المجموعات', 'Groups'), t('عامل', 'Worker'), t('عامل بكارة', 'Worker with cart'), t('المشرفون', 'Supervisors'),
                    t('حضور', 'Present'), t('غياب', 'Absent'), t('إجازة', 'Leave'), t('مهمة', 'Duty'), t('بدون تسجيل', 'No entry')])
                    cell(h, strong: true, color: PdfColors.white)]),
              for (final city in cities) pw.TableRow(children: [
                cell(attendanceInstitutionName(city.name, english: english), strong: true), cell('${city.groups.length}'),
                cell('${city.workers - city.cartWorkers}'), cell('${city.cartWorkers}'), cell('${city.supervisors}'),
                cell('${city.total.present}'), cell('${city.total.absent}'),
                cell('${city.total.leave}'), cell('${city.total.mission}'),
                cell('${city.total.noEntry}'),
              ]),
            ])),
          pw.SizedBox(height: 17),
          pw.Container(padding: const pw.EdgeInsets.all(13),
              decoration: pw.BoxDecoration(color: ReportTheme.primarySoft,
                  borderRadius: pw.BorderRadius.circular(8)),
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                txt(t('طريقة قراءة التقرير', 'How to read the report'), strong: true, size: 10),
                pw.SizedBox(height: 5),
                txt(t('كل عدد حالة فرد في يوم واحد. عدم التسجيل منفصل عن الغياب. صفحات البلديات تعرض المجموعات فقط، بلا أسماء أفراد.', 'Each count represents a person on one day. Unrecorded days are separate from absences. Municipality pages show groups and counts.'), size: 9),
                pw.SizedBox(height: 3),
                txt(t('أيام الفترة من اليمين إلى اليسار، اسم اليوم فوق التاريخ، والجمعة مميزة بلون أغمق.', 'Dates run from left to right with the weekday above the date. Fridays are shaded.'), size: 9),
              ])),
        ]));
    for (final city in cities) {
      final groups = city.groups.values.toList()..sort((a, b) => a.name.compareTo(b.name));
      doc.addPage(pw.MultiPage(pageFormat: PdfPageFormat.a3.landscape,
          margin: const pw.EdgeInsets.all(26), textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
          theme: pw.ThemeData.withFont(base: regular, bold: bold),
          header: (_) => header('${t('كشف البلدية', 'Municipality report')}: ${attendanceInstitutionName(city.name, english: english)}'), footer: footer,
          build: (_) => [
            pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Row(children: [
              metric(t('المجموعات', 'Groups'), '${groups.length}'), metric(t('العمال', 'Workers'), '${city.workers}'),
              metric(t('المشرفون', 'Supervisors'), '${city.supervisors}'), metric(t('حضور', 'Present'), '${city.total.present}'),
              metric(t('غياب', 'Absent'), '${city.total.absent}'), metric(t('بدون تسجيل', 'No entry'), '${city.total.noEntry}'),
            ])),
            pw.SizedBox(height: 14),
            txt(t('كل خانة يومية: حضور / غياب للمجموعة  •  الإجازة والمهمة وعدم التسجيل في المجاميع الأخيرة.', 'Each daily cell shows present / absent. The final columns give leave, duty and unrecorded totals.'), size: 9),
            pw.SizedBox(height: 9),
            pw.Directionality(textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Table(
              border: pw.TableBorder.all(color: ReportTheme.line, width: .5),
              columnWidths: {0: const pw.FixedColumnWidth(150),
                1: const pw.FixedColumnWidth(45), 2: const pw.FixedColumnWidth(45),
                3: const pw.FixedColumnWidth(45),
                for (var i = 4; i < 24; i++) i: const pw.FixedColumnWidth(32),
                for (var i = 24; i < 29; i++) i: const pw.FixedColumnWidth(42)},
              children: [
                pw.TableRow(decoration: const pw.BoxDecoration(color: ReportTheme.primary), children: [
                  for (final h in [t('المجموعة', 'Group'), t('عامل', 'Worker'), t('عامل بكارة', 'Worker with cart'), t('مشرفون', 'Supervisors')]) cell(h, strong: true, color: PdfColors.white, height: 38),
                  for (final day in days) dayHeading(day),
                  for (final h in [t('حضور', 'Present'), t('غياب', 'Absent'), t('إجازة', 'Leave'), t('مهمة', 'Duty'), t('بدون', 'No entry')])
                    cell(h, strong: true, color: PdfColors.white, height: 38),
                ]),
                for (final group in groups) pw.TableRow(children: [
                  cell(group.name, strong: true), cell('${group.workers - group.cartWorkers}'),
                  cell('${group.cartWorkers}'), cell('${group.supervisors}'),
                  for (final day in days) cell(
                    '${group.byDay[_day(day)]?.present ?? 0}/${group.byDay[_day(day)]?.absent ?? 0}',
                    background: day.weekday == DateTime.friday ? ReportTheme.primarySoft : null),
                  cell('${group.total.present}'), cell('${group.total.absent}'),
                  cell('${group.total.leave}'), cell('${group.total.mission}'),
                  cell('${group.total.noEntry}'),
                ]),
              ])),
            pw.SizedBox(height: 17),
            pw.Container(padding: const pw.EdgeInsets.all(13),
                decoration: pw.BoxDecoration(color: ReportTheme.primarySoft,
                    borderRadius: pw.BorderRadius.circular(8)),
                child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  txt(t('قراءة أعداد اليوم', 'Daily counts'), strong: true, size: 10),
                  pw.SizedBox(height: 5),
                  txt(t('تكتب الخانة حضور/غياب. تشمل إجماليات الحضور والغياب والإجازة والمهمة وعدم التسجيل العمال والمشرفين، ولا يظهر اسم أي فرد.', 'Cells show present / absent. Totals include workers and supervisors.'), size: 9),
                ])),
            officialReportSignatures(font: bold, english: english, roles: english ? const ['Group supervisor', 'Municipal coordinator', 'Services council coordinator', 'UNICEF director'] : attendanceSignatureRoles),
          ]));
    }
    return Uint8List.fromList(await doc.save());
  }
}
