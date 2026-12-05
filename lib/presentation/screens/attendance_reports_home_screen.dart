import '../../core/services/official_report_footer.dart';
import '../../core/services/official_report_header.dart';
import '../widgets/app_navigation_bar.dart';
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/localization.dart';
import '../../core/services/data_service.dart';
import '../../core/services/auth_service.dart';
import '../../core/models/core_models.dart';
import '../../core/services/pdf_file_saver.dart';
import '../widgets/app_design.dart';
import '../widgets/eco_shortcuts.dart';
import 'monthly_attendance_report_screen.dart';
import 'group_attendance_report_screen.dart';
import 'municipality_attendance_report_screen.dart';
import 'all_municipalities_attendance_report_screen.dart';

class AttendanceReportsHomeScreen extends StatefulWidget {
  final bool leavesOnly;
  final bool showDailyDetails;
  const AttendanceReportsHomeScreen({super.key, this.leavesOnly = false, this.showDailyDetails = false});
  @override
  State<AttendanceReportsHomeScreen> createState() => _AttendanceReportsHomeScreenState();
}

class _AttendanceReportsHomeScreenState extends State<AttendanceReportsHomeScreen> {
  DateTime selectedDate = DateTime.now();
  String exportLanguage = 'ar';
  bool showGroups = false;
  bool busy = false;
  int page = 0;
  static const pageSize = 25;
  List<Map<String, dynamic>> roster = [];

  @override
  void initState() {
    super.initState();
    if (widget.leavesOnly || widget.showDailyDetails) _loadRoster();
  }
  Future<void> _loadRoster() async {
    final user = context.read<AuthService>().currentUser;
    if (user == null || Firebase.apps.isEmpty) return;
    try {
      final collected = <Map<String, dynamic>>[];
      for (final role in ['worker', 'group_supervisor']) {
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
    } catch (_) { /* Keep offline attendance records usable if roster access is unavailable. */ }
  }

  @override
  Widget build(BuildContext context) {
    final arabic = context.watch<LocaleController>().isArabic;
    if (!widget.leavesOnly && !widget.showDailyDetails) return _shortcuts(arabic);
    final operations = context.watch<DataService>().operations;
    final currentUser = context.watch<AuthService>().currentUser;
    final records = operations.where((e) {
      if (e['_entity'] != 'attendance' || e['isDeleted'] == true || !_canViewAttendance(e, currentUser)) return false;
      final raw = e['createdAt'] ?? e['date'] ?? e['timestamp'];
      final date = raw is DateTime ? raw : raw is Timestamp ? raw.toDate() : DateTime.tryParse('$raw');
      return date != null && date.year == selectedDate.year && date.month == selectedDate.month && date.day == selectedDate.day;
    }).toList();
    final recordedIds = records.map((e) => '${e['workerId'] ?? ''}').where((id) => id.isNotEmpty).toSet();
    for (final person in roster) {
      final id = '${person['id'] ?? ''}';
      if (id.isEmpty || recordedIds.contains(id)) continue;
      records.add({'workerId': id, 'workerName': person['name'] ?? person['username'] ?? id, 'workerRole': person['workerRole'] ?? person['role'] ?? 'worker', 'groupId': person['groupId'] ?? '', 'groupName': person['groupName'] ?? person['groupId'] ?? '', 'status': 'no_entry', 'ppeComplete': false, 'createdAt': selectedDate.toIso8601String(), 'isRosterOnly': true});
    }
    if (widget.leavesOnly) records.removeWhere((record) => !const ['leave', 'on_leave', 'إجازة', 'permission', 'إذن خاص'].contains(record['status']));
    records.sort((a,b) => '${a['workerName'] ?? ''}'.compareTo('${b['workerName'] ?? ''}'));
    final pages = (records.length / pageSize).ceil();
    final currentPage = pages == 0 ? 0 : page.clamp(0, pages - 1).toInt();
    final visibleRecords = records.skip(currentPage * pageSize).take(pageSize);
    final present = records.where((e) => e['status'] == 'present' || e['status'] == 'حضور').length;
    final absent = records.where((e) => ['absent','غياب','excused_absence','unexcused_absence'].contains(e['status'])).length;
    final late = records.where((e) => ['late', 'متأخر'].contains(e['status'])).length;
    final leave = records.where((e) => ['leave', 'on_leave', 'إجازة'].contains(e['status'])).length;
    return Directionality(textDirection: arabic ? ui.TextDirection.rtl : ui.TextDirection.ltr, child: Scaffold(
      appBar: AppBar(bottom: const AppNavigationBar(), title: AppText(widget.leavesOnly ? 'سجل الإجازات والأذونات' : 'تقارير الحضور'), actions: [IconButton(tooltip: 'التقرير الشهري التقويمي', onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const MonthlyAttendanceReportScreen())), icon: const Icon(Icons.calendar_month))]),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const AppText('تقرير الحضور والغياب التفصيلي / Detailed Attendance Report', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Color(0xFF07589B))),
          const SizedBox(height: 8),
          Row(children: [Expanded(child: Text(DateFormat('yyyy-MM-dd').format(selectedDate))), TextButton.icon(onPressed: () async { final d = await showDatePicker(context: context, initialDate: selectedDate, firstDate: DateTime(2020), lastDate: DateTime(2100)); if (d != null && mounted) setState(() { selectedDate = d; page = 0; }); }, icon: const Icon(Icons.calendar_today), label: const AppText('اختيار التاريخ'))]),
          Row(children: [const Text('لغة التصدير:'), const SizedBox(width: 8), DropdownButton<String>(value: exportLanguage, items: const [DropdownMenuItem(value: 'ar', child: Text('العربية')), DropdownMenuItem(value: 'en', child: Text('English'))], onChanged: (v) { if (v != null) setState(() => exportLanguage = v); }), const Spacer(), IconButton(tooltip: 'معاينة وطباعة', onPressed: busy || records.isEmpty ? null : () => _preview(records), icon: const Icon(Icons.preview_outlined)), IconButton(tooltip: 'تصدير PDF', onPressed: busy || records.isEmpty ? null : () => _export(records), icon: const Icon(Icons.picture_as_pdf_outlined))]),
        ]))),
        Wrap(spacing: 8, runSpacing: 8, children: [_kpi('السجلات', records.length), _kpi('الحضور', present), _kpi('الغياب', absent), _kpi('التأخير', late), _kpi('الإجازات', leave)]),
        const SizedBox(height: 12),
        if (records.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(18), child: AppText('لا توجد سجلات حضور فعلية لهذا التاريخ في البيانات المتاحة. لا يتم إنشاء أسماء أو حالات افتراضية.')))
        else Card(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: DataTable(columns: [const DataColumn(label: Text('العامل / المشرف')), const DataColumn(label: Text('الصفة')), const DataColumn(label: Text('الحالة')), const DataColumn(label: Text('وقت الحضور')), const DataColumn(label: Text('وقت الانصراف')), const DataColumn(label: Text('معدات الوقاية')), const DataColumn(label: Text('إجراء'))], rows: [for (final r in visibleRecords) DataRow(cells: [DataCell(Text('${r['workerName'] ?? r['workerId'] ?? 'غير محدد'}')), DataCell(Text(_role('${r['workerRole'] ?? 'worker'}'))), DataCell(Text(_status('${r['status'] ?? ''}'))), DataCell(Text(_timeLabel(r['checkInAt'] ?? r['checkInTime']))), DataCell(Text(_timeLabel(r['checkOutAt'] ?? r['checkOutTime']))), DataCell(Text(r['ppeComplete'] == true ? 'مكتملة' : '—')), DataCell((currentUser?.role == 'group_supervisor' && !r.containsKey('isRosterOnly') && (r['status'] == 'present' || r['status'] == 'حضور') && '${r['checkOutAt'] ?? r['checkOutTime'] ?? ''}'.isEmpty) ? IconButton(tooltip: 'تسجيل الانصراف الآن', onPressed: busy ? null : () => _checkOut(r), icon: const Icon(Icons.logout)) : const SizedBox.shrink())])]))),
        if (pages > 1) Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(tooltip: arabic ? 'السابق' : 'Previous', icon: const Icon(Icons.arrow_back), onPressed: currentPage > 0 ? () => setState(() => page = currentPage - 1) : null),
          Text('${currentPage + 1} / $pages'),
          IconButton(tooltip: arabic ? 'التالي' : 'Next', icon: const Icon(Icons.arrow_forward),
            onPressed: currentPage + 1 < pages ? () => setState(() => page = currentPage + 1) : null),
        ]),
      ]),
    ));
  }

  Widget _shortcuts(bool arabic) {
    final role = context.watch<AuthService>().currentUser?.role;
    void open(Widget screen) => Navigator.push(context,
        MaterialPageRoute<void>(builder: (_) => screen));
    return Directionality(
      textDirection: arabic ? ui.TextDirection.rtl : ui.TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(bottom: const AppNavigationBar(), title: const AppText('تقارير الحضور')),
        body: ListView(padding: const EdgeInsets.all(14), children: [
          AiSectionCard(
            title: 'اختر تقرير الحضور',
            subtitle: 'تفتح الفلاتر والسجلات بعد اختيار التقرير.',
            feature: 'attendance',
            child: EcoShortcutGrid(cards: [
              EcoShortcutCard(
                title: 'الحضور اليومي', subtitle: 'السجلات وتسجيل الانصراف',
                feature: 'attendance', icon: Icons.today_outlined,
                onTap: () => open(const AttendanceReportsHomeScreen(showDailyDetails: true)),
              ),
              EcoShortcutCard(
                title: 'حضور المجموعة', subtitle: 'كشف أسبوعي أو ٢٠ يومًا',
                feature: 'attendance', icon: Icons.groups_outlined,
                onTap: () => open(const GroupAttendanceReportScreen()),
              ),
              if (role == 'municipality_coordinator')
                EcoShortcutCard(
                  title: 'حضور البلدية', subtitle: 'المجموعات والأسماء — ٢٠ يومًا',
                  feature: 'attendance', icon: Icons.location_city_outlined,
                  onTap: () => open(const MunicipalityAttendanceReportScreen()),
                ),
              if (role == 'jsc_coordinator' || role == 'donor_manager')
                EcoShortcutCard(
                  title: 'حضور البلديات', subtitle: 'ملخص البلديات والمجموعات — ٢٠ يومًا',
                  feature: 'attendance', icon: Icons.account_balance_outlined,
                  onTap: () => open(const AllMunicipalitiesAttendanceReportScreen()),
                ),
              EcoShortcutCard(
                title: 'التقرير الشهري', subtitle: 'تقويم الحضور والغياب',
                feature: 'attendance', icon: Icons.calendar_month_outlined,
                onTap: () => open(const MonthlyAttendanceReportScreen()),
              ),
              EcoShortcutCard(
                title: 'الإجازات والأذونات', subtitle: 'سجل الإجازات والأذونات الخاصة',
                feature: 'attendance', icon: Icons.event_available_outlined,
                onTap: () => open(const AttendanceReportsHomeScreen(leavesOnly: true)),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  String _timeLabel(dynamic raw) {
    if (raw == null || '$raw'.trim().isEmpty) return '—';
    final value = raw is DateTime ? raw : raw is Timestamp ? raw.toDate() : DateTime.tryParse('$raw');
    return value == null ? '$raw' : DateFormat('HH:mm').format(value.toLocal());
  }

  Future<void> _checkOut(Map<String, dynamic> row) async {
    final user = context.read<AuthService>().currentUser;
    if (user == null || user.role != 'group_supervisor') return;
    final id = '${row['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: AppText('لا يمكن تسجيل الانصراف: معرّف سجل الحضور غير موجود.')));
      return;
    }
    final now = DateTime.now();
    setState(() => busy = true);
    try {
      await context.read<DataService>().enqueue('attendance_checkout', 'update', <String, dynamic>{...row, 'id': id, 'checkOutAt': now.toIso8601String(), 'checkOutTime': DateFormat('HH:mm').format(now), 'checkoutRecordedBy': user.id, 'updatedAt': now.toIso8601String()});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: AppText('تم تسجيل وقت الانصراف وإضافته إلى قائمة المزامنة.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: AppText('تعذر تسجيل الانصراف: $e')));
    } finally { if (mounted) setState(() => busy = false); }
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

  Future<Uint8List> _pdfBytes(List<Map<String, dynamic>> records) async {
    final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'));
    final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
    final en = exportLanguage == 'en';
    final rows = <pw.TableRow>[
      pw.TableRow(children: [if (showGroups) _cell(en ? 'Group' : 'المجموعة', bold), _cell(en ? 'Worker / Supervisor' : 'العامل / المشرف', bold), _cell(en ? 'Role' : 'الصفة', bold), _cell(en ? 'Status' : 'الحالة', bold), _cell(en ? 'Clock-in' : 'وقت الحضور', bold), _cell(en ? 'Clock-out' : 'وقت الانصراف', bold), _cell(en ? 'PPE' : 'معدات الوقاية', bold)]),
      for (final r in records) pw.TableRow(children: [if (showGroups) _cell('${r['groupName'] ?? r['groupId'] ?? '—'}', regular), _cell('${r['workerName'] ?? r['workerId'] ?? '—'}', regular), _cell(_role('${r['workerRole'] ?? 'worker'}', en: en), regular), _cell(_status('${r['status'] ?? ''}', en: en), regular), _cell(_timeLabel(r['checkInAt'] ?? r['checkInTime']), regular), _cell(_timeLabel(r['checkOutAt'] ?? r['checkOutTime']), regular), _cell(r['ppeComplete'] == true ? (en ? 'Complete' : 'مكتملة') : '—', regular)]),
    ];
    final prefs = await SharedPreferences.getInstance();
    pw.ImageProvider? logo(String key) { final raw = prefs.getString(key); if (raw == null || raw.isEmpty) return null; try { return pw.MemoryImage(base64Decode(raw)); } catch (_) { return null; } }
    final municipalityLogo = logo('report_municipality_logo_base64');
    final councilLogo = logo('report_council_logo_base64');
    final unicefLogo = logo('report_unicef_logo_base64');
    final municipalityName = prefs.getString('report_municipality_name') ?? '';
    final councilName = prefs.getString('report_council_name') ?? '';
    final projectName = prefs.getString('report_project_name') ?? '';
    final issuedAt = DateTime.now();
    final doc = pw.Document();
    doc.addPage(pw.MultiPage(pageFormat: PdfPageFormat.a4.landscape, margin: const pw.EdgeInsets.all(28), textDirection: en ? pw.TextDirection.ltr : pw.TextDirection.rtl, theme: pw.ThemeData.withFont(base: regular, bold: bold), header: (_) => officialReportHeader(
      regular: regular, bold: bold, title: en ? 'Detailed Attendance and Absence Report' : 'تقرير الحضور والغياب التفصيلي',
      issuedAt: issuedAt, english: en,
      municipality: municipalityName, council: councilName,
        municipalityLogo: municipalityLogo, councilLogo: councilLogo, unicefLogo: unicefLogo,
      details: [
        if (projectName.isNotEmpty) '${en ? 'Cycle' : 'الدورة'}: $projectName',
        '${en ? 'Attendance date' : 'تاريخ الدوام'}: ${DateFormat('dd/MM/yyyy').format(selectedDate)}',
      ],
    ), footer: (context) => officialReportFooter(context, font: regular, english: en),
    build: (_) => [
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 10),
        decoration: pw.BoxDecoration(color: PdfColors.blue50, borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          for (final item in <String>[
            '${en ? 'Workers' : 'العاملون'}: ${records.length}',
            '${en ? 'Present' : 'حاضر'}: ${records.where((e) => e['status'] == 'present' || e['status'] == 'حضور').length}',
            '${en ? 'Absent' : 'غائب'}: ${records.where((e) => ['absent','غياب','excused_absence','unexcused_absence'].contains(e['status'])).length}',
            '${en ? 'Late' : 'متأخر'}: ${records.where((e) => ['late','متأخر'].contains(e['status'])).length}',
          ]) pw.Text(item, style: pw.TextStyle(font: bold, fontSize: 8, color: PdfColors.blue900)),
        ]),
      ),
      pw.SizedBox(height: 12),
      pw.Directionality(textDirection: en ? pw.TextDirection.ltr : pw.TextDirection.rtl, child: pw.Table(border: pw.TableBorder.all(color: PdfColors.grey400, width: .5), columnWidths: {for (var i = 0; i < (showGroups ? 5 : 4); i++) i: const pw.FlexColumnWidth()}, children: rows)),
      pw.SizedBox(height: 8), pw.Text('${en ? 'Records' : 'عدد السجلات'}: ${records.length} • ${en ? 'Present' : 'حضور'}: ${records.where((e) => e['status'] == 'present' || e['status'] == 'حضور').length} • ${en ? 'Absent' : 'غياب'}: ${records.where((e) => ['absent','غياب','excused_absence','unexcused_absence'].contains(e['status'])).length}', style: pw.TextStyle(font: regular, fontSize: 8)),
    ]));
    return Uint8List.fromList(await doc.save());
  }
  pw.Widget _cell(String text, pw.Font font) => pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text(text, style: pw.TextStyle(font: font, fontSize: 8)));
  Future<void> _preview(List<Map<String, dynamic>> rows) async { setState(() => busy = true); try { final bytes = await _pdfBytes(rows); if (mounted) await Printing.layoutPdf(onLayout: (_) async => bytes); } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: AppText('تعذرت المعاينة: $e'))); } finally { if (mounted) setState(() => busy = false); } }
  Future<void> _export(List<Map<String, dynamic>> rows) async { setState(() => busy = true); try { final bytes = await _pdfBytes(rows); final path = await savePdfBytes(bytes, 'daily_attendance_${DateFormat('yyyyMMdd').format(selectedDate)}_$exportLanguage.pdf'); if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: AppText(path == null ? 'تعذر حفظ PDF' : 'تم إنشاء PDF: $path'))); } catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: AppText('تعذر التصدير: $e'))); } finally { if (mounted) setState(() => busy = false); } }
  Widget _kpi(String label, int value) => SizedBox(width: 105, child: Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(children: [Text(label), Text('$value', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900))]))));
  String _role(String value, {bool en = false}) => switch (value) {'group_supervisor' => en ? 'Supervisor' : 'مشرف', 'worker_with_cart' => en ? 'Worker with cart' : 'عامل بكارة', 'worker' => en ? 'Worker' : 'عامل', _ => value};
  String _status(String value, {bool en = false}) {
    if (value == 'no_entry') return en ? 'No entry' : 'لم يسجل';
    if (value == 'present' || value == 'حضور') return en ? 'Present' : 'حضور';
    if (value == 'absent' || value == 'غياب') return en ? 'Absent' : 'غياب';
    if (value == 'excused_absence') return en ? 'Excused' : 'غياب بعذر';
    if (value == 'unexcused_absence') return en ? 'Unexcused' : 'غياب دون عذر';
    if (value.isEmpty) return en ? 'No entry' : 'لا يوجد تسجيل';
    return value;
  }
}
