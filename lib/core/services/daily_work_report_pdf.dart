import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'daily_report_data.dart';
import 'report_theme.dart';
import 'attendance_report_display.dart';
import 'daily_work_report_photo.dart';
import 'official_report_footer.dart';
import 'official_report_header.dart';
import 'report_branding_store.dart';
import 'report_format.dart';
import 'report_ratios.dart';
import 'work_report_summary.dart';

/// Official exports use saved values. Drafts are visibly marked on every page.
class DailyWorkReportPdf {
  const DailyWorkReportPdf._();

  static const _projectTitle = 'تشغيل عمال جمع نفايات و عمال نظافة مع عربة كارو';
  static const _councilTitle = 'مجلس الخدمات المشترك لإدارة النفايات الصلبة';
  static Future<Uint8List> build(
    Map<String, dynamic> report, {
    DailyWorkReportPhoto? fieldPhoto,
    List<DailyWorkReportPhoto> fieldPhotos = const [],
    int failedPhotos = 0,
    bool photosUnavailable = false,
    bool draft = false,
  }) async {
    final saved = DailyReportData.saved(report);
    if (!WorkReportSummary.isWorkReport(saved) || saved['isDeleted'] == true) {
      throw StateError('هذا السجل ليس تقرير عمل يوميًا صالحًا للطباعة.');
    }
    if (!draft && !DailyReportData.approved(saved))
      throw StateError(
        'التصدير الرسمي متاح بعد الاعتماد. استخدم معاينة مسودة.',
      );
    return _build(
      saved,
      [saved],
      [...fieldPhotos, if (fieldPhoto != null) fieldPhoto].take(8).toList(),
      draft: draft,
      failedPhotos: failedPhotos,
      photosUnavailable: photosUnavailable,
    );
  }

  static Future<Uint8List> buildMunicipality({
    required List<Map<String, dynamic>> reports,
    required String municipality,
    required DateTime day,
    required bool draft,
    List<DailyWorkReportPhoto> fieldPhotos = const [],
    int failedPhotos = 0,
    bool photosUnavailable = false,
    int? missingGroups,
    String reportNumber = '',
  }) async {
    final rows = DailyReportData.municipalityReports(
      reports,
      municipality: municipality,
      day: day,
      draft: draft,
    );
    if (rows.isEmpty)
      throw StateError('لا توجد تقارير مؤهلة لهذا اليوم والبلدية.');
    final approved = rows.where(DailyReportData.approved).toList();
    final basis = draft ? rows : approved;
    final summary = <String, dynamic>{
      'municipalityName': municipality,
      'workDate': day,
      'councilName': rows.first['councilName'],
      'status': draft ? 'draft' : 'approved',
      'officialReportNumber': reportNumber,
      for (final key in DailyReportData.countKeys)
        key: DailyReportData.total(basis, key),
      'sourceSnapshot': {
        'serverConfirmed': basis.every(
          (r) => DailyReportData.snapshot(r)['serverConfirmed'] == true,
        ),
        'needsReview': basis.any((r) => !DailyReportData.complete(r)),
        'activeTrips': DailyReportData.total(
          basis,
          'activeTrips',
          source: true,
        ),
        'cancelledTrips': DailyReportData.total(
          basis,
          'cancelledTrips',
          source: true,
        ),
      },
    };
    return _build(
      summary,
      rows,
      fieldPhotos.take(12).toList(),
      draft: draft,
      municipalityReport: true,
      missingGroups: missingGroups,
      failedPhotos: failedPhotos,
      photosUnavailable: photosUnavailable,
    );
  }

  static Future<Uint8List> _build(
    Map<String, dynamic> report,
    List<Map<String, dynamic>> rows,
    List<DailyWorkReportPhoto> photos, {
    required bool draft,
    bool municipalityReport = false,
    int failedPhotos = 0,
    bool photosUnavailable = false,
    int? missingGroups,
  }) async {
    await ReportFormat.initialize();
    final day = DailyReportData.date(report['workDate']);
    if (day == null) throw StateError('تاريخ العمل غير مسجل.');
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'),
    );
    final symbols = pw.Font.ttf(
      await rootBundle.load('assets/fonts/ReportSymbols.ttf'),
    );
    final prefs = await ReportBrandingStore.read(
      municipality: '${report['municipalityName'] ?? ''}',
      council: '${report['councilName'] ?? ''}',
      allowLocalMunicipality: false,
    );
    pw.ImageProvider? logo(String key) {
      try {
        final raw = prefs.getString(key);
        return raw == null ? null : pw.MemoryImage(base64Decode(raw));
      } catch (_) {
        return null;
      }
    }

    String value(String key) => '${report[key] ?? ''}'.trim();
    final municipality = value('municipalityName');
    final council = value('councilName').isNotEmpty
        ? value('councilName')
        : prefs.getString('report_council_name') ?? '';
    final cycleNames = rows
        .map((row) => WorkReportSummary.text(row['cycleName']))
        .toSet();
    final String cycle;
    if (cycleNames.contains('') || cycleNames.isEmpty) {
      cycle = '—';
    } else if (cycleNames.length == 1) {
      cycle = cycleNames.single;
    } else {
      cycle = 'دورات متعددة';
    }
    final source = DailyReportData.snapshot(report);
    final warnings = <String>{...DailyReportData.issues(report)};
    if (municipalityReport) {
      warnings.removeWhere((v) => v.startsWith('حالة التقرير:'));
      if (rows.any((r) => !DailyReportData.approved(r)))
        warnings.add(
          'تتضمن المعاينة تقارير مرسلة غير معتمدة، وتظهر منفصلة في الملخص',
        );
      if (missingGroups == null)
        warnings.add('عدد المجموعات التي لم ترسل غير متاح من قائمة مكتملة');
    }
    final validPhotos = <DailyWorkReportPhoto>[];
    for (final photo in photos) {
      final bytes = await compressReportPhoto(photo.bytes);
      if (bytes == null) {
        failedPhotos++;
      } else {
        validPhotos.add(DailyWorkReportPhoto(bytes, photo.caption));
      }
    }
    pw.Widget text(
      String v, {
      double size = 9,
      bool strong = false,
      PdfColor color = ReportTheme.ink,
    }) => pw.Text(
      v,
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
      overflow: pw.TextOverflow.span,
      style: pw.TextStyle(
        font: strong ? bold : regular,
        fontSize: size,
        color: color,
        lineSpacing: 3,
      ),
    );
    const green = ReportTheme.primary;
    const grid = ReportTheme.line;
    const panel = ReportTheme.primarySoft;
    pw.Widget title(String v) => pw.Container(
      width: double.infinity,
      margin: const pw.EdgeInsets.only(top: 9, bottom: 5),
      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: const pw.BoxDecoration(
        color: panel,
        border: pw.Border(bottom: pw.BorderSide(color: grid, width: .5)),
      ),
      child: text(v, strong: true, size: 10, color: green),
    );
    List<pw.Widget> section(String heading, List<(String, String)> fields) {
      final populated = fields.where((f) => f.$2.trim().isNotEmpty).toList();
      if (populated.isEmpty) return [];
      return [
        pw.NewPage(freeSpace: 85),
        title(heading),
        for (final field in populated) ...[
          pw.NewPage(freeSpace: 50),
          text(field.$1, strong: true, color: PdfColors.teal800),
          pw.SizedBox(height: 3),
          text(field.$2),
          pw.SizedBox(height: 8),
        ],
      ];
    }

    String combined(String key) => rows
        .map((r) => '${r[key] ?? ''}'.trim())
        .where((v) => v.isNotEmpty)
        .toSet()
        .join('\n\n');
    pw.Widget cell(String v, {bool heading = false, bool supervisor = false}) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
      child: text(v, size: 8, strong: heading || supervisor,
        color: heading ? PdfColors.white : supervisor ? PdfColors.teal800 : ReportTheme.ink),
    );
    pw.Widget table(List<String> headings, List<List<String>> values, {
      Set<int> supervisorRows = const {},
    }) =>
        pw.Table(
          defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
          border: pw.TableBorder.all(color: grid, width: .5),
          children: [
            pw.TableRow(
              repeat: true,
              decoration: const pw.BoxDecoration(color: green),
              children: headings.reversed
                  .map((v) => cell(v, heading: true))
                  .toList(),
            ),
            for (var i = 0; i < values.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: i.isOdd ? ReportTheme.alternateRow : PdfColors.white,
                ),
                children: [
                  for (var col = values[i].length - 1; col >= 0; col--)
                    cell(values[i][col], supervisor: col == 0 && supervisorRows.contains(i)),
                ],
              ),
          ],
        );
    pw.Widget metric(String name, num? n, {bool absence = false}) => pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.all(7),
        margin: const pw.EdgeInsets.symmetric(horizontal: 2),
        decoration: pw.BoxDecoration(
          color: absence ? ReportTheme.absentSoft : panel,
          border: pw.Border.all(color: grid, width: .5),
          borderRadius: pw.BorderRadius.circular(4),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            text(name, size: 8),
            text(
              ReportFormat.number(n),
              size: 19,
              strong: true,
              color: absence ? ReportTheme.absent : green,
            ),
          ],
        ),
      ),
    );
    final leaveCounts = [
      'specialLeave',
      'sickLeave',
      'otherAbsence',
    ].map((k) => DailyReportData.count(report[k])).toList();
    final leaves = leaveCounts.any((n) => n == null)
        ? null
        : leaveCounts.fold<int>(0, (n, v) => n + v!);
    pw.Widget attendanceRing(List<int> counts, int total) {
      final segments = StringBuffer();
      var offset = 0;
      String point(num value) {
        final angle = 2 * math.pi * value / total - math.pi / 2;
        return '${(30 + 24 * math.cos(angle)).toStringAsFixed(3)} '
            '${(30 + 24 * math.sin(angle)).toStringAsFixed(3)}';
      }
      final colors = [ReportTheme.primaryArgb, ReportTheme.absentAccentArgb, ReportTheme.leaveArgb];
      for (var index = 0; index < counts.length; index++) {
        final count = counts[index];
        if (count == 0) continue;
        final color = '#${(colors[index] & 0xffffff).toRadixString(16).padLeft(6, '0')}';
        if (count == total) {
          segments.write('<circle cx="30" cy="30" r="24" fill="none" '
              'stroke="$color" stroke-width="7"/>');
        } else {
          final largeArc = count * 2 > total ? 1 : 0;
          segments.write('<path d="M${point(offset)} A24 24 0 $largeArc 1 '
              '${point(offset + count)}" fill="none" stroke="$color" stroke-width="7"/>');
        }
        offset += count;
      }
      return pw.Stack(
        alignment: pw.Alignment.center,
        children: [
          pw.SvgImage(
            width: 60,
            height: 60,
            svg: '<svg xmlns="http://www.w3.org/2000/svg" width="60" height="60" '
                'viewBox="0 0 60 60">$segments</svg>',
          ),
          pw.Text(
            RatioMath.display(RatioMath.percent(counts.first, total)),
            textDirection: pw.TextDirection.ltr,
            style: pw.TextStyle(font: bold, fontSize: 10, color: green),
          ),
        ],
      );
    }

    pw.Widget distribution(
      String heading,
      List<int?> values,
      List<String> labels,
      String basis, {
      bool circular = false,
    }) {
      final known =
          values.every((v) => v != null) &&
          (municipalityReport
              ? rows.every(DailyReportData.complete)
              : DailyReportData.complete(report));
      final total = known ? values.fold<int>(0, (sum, v) => sum + v!) : 0;
      return pw.Container(
        margin: const pw.EdgeInsets.only(top: 7),
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: PdfColors.teal100),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            text(heading, strong: true),
            pw.SizedBox(height: 4),
            if (circular && total > 0)
              pw.Center(child: attendanceRing(values.cast<int>(), total))
            else if (total > 0)
              pw.Row(
                children: [
                  for (var i = 0; i < values.length; i++)
                    if (values[i]! > 0)
                      pw.Expanded(
                        flex: values[i]!,
                        child: pw.Container(
                          height: 9,
                          color: [
                            PdfColors.teal700,
                            PdfColors.grey500,
                            PdfColors.orange400,
                          ][i],
                        ),
                      ),
                ],
              ),
            pw.SizedBox(height: 4),
            pw.Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                for (var i = 0; i < values.length; i++)
                  pw.Row(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      if (circular) ...[
                        pw.Container(width: 5, height: 5, color: [green, ReportTheme.absentAccent, ReportTheme.leave][i]),
                        pw.SizedBox(width: 3),
                      ],
                      text('${labels[i]}: ', size: 8),
                      pw.Text(
                        '${ReportFormat.number(values[i])} (${RatioMath.display(known ? RatioMath.percent(values[i], total) : null)})',
                        textDirection: pw.TextDirection.ltr,
                        style: pw.TextStyle(font: regular, fontSize: 8),
                      ),
                    ],
                  ),
              ],
            ),
            text(basis, size: 7),
          ],
        ),
      );
    }

    String time(dynamic raw) {
      final at = DailyReportData.date(raw);
      if (at != null) return ReportFormat.time(at);
      return RegExp(r'^\d{2}:\d{2}$').hasMatch('$raw') ? '$raw' : '—';
    }

    const statuses = {
      'present': attendancePresentMark,
      'حضور': attendancePresentMark,
      'absent': attendanceAbsentMark,
      'غياب': attendanceAbsentMark,
      'sick_leave': 'إجازة مرضية',
      'permission': 'إجازة خاصة',
      'special_leave': 'إجازة خاصة',
      'leave': 'إجازة',
      'excused_absence': '$attendanceAbsentMark بعذر',
      'unexcused_absence': '$attendanceAbsentMark دون عذر',
      'external_task': 'مهمة خارجية',
    };
    final rawAttendance = source['attendanceRows'];
    final attendance = rawAttendance is List ? rawAttendance.whereType<Map>().toList() : const <Map>[];
    final issuedAt =
        DailyReportData.date(report['approvedAt']) ??
        DailyReportData.date(report['submittedAt']) ??
        DateTime.now();
    final number = value('officialReportNumber');
    Future<Uint8List> render(List<DailyWorkReportPhoto> prepared) async {
      final doc = pw.Document();
      doc.addPage(
        pw.MultiPage(
          maxPages: 500,
          pageTheme: pw.PageTheme(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.fromLTRB(30, 26, 30, 30),
            textDirection: pw.TextDirection.rtl,
            theme: pw.ThemeData.withFont(
              base: regular,
              bold: bold,
              fontFallback: [symbols],
            ),
          ),
          header: (_) => officialReportHeader(
            regular: regular,
            bold: bold,
            title: municipalityReport
                ? 'تقرير الأعمال اليومي للبلدية'
                : 'تقرير الأعمال اليومي للمجموعة',
            issuedAt: issuedAt,
            municipality: municipality,
            council: council.isEmpty ? _councilTitle : council,
            showAllInstitutionNames: true,
            municipalityLogo: logo('report_municipality_logo_base64'),
            councilLogo: logo('report_council_logo_base64'),
            unicefLogo: logo('report_unicef_logo_base64'),
            reportNumber: draft ? '' : number,
            details: [
              _projectTitle,
              'الدورة: $cycle',
              'تاريخ العمل: ${ReportFormat.weekday(day)} ${ReportFormat.date(day)}',
              if (draft)
                'مسودة'
              else if (municipalityReport)
                'مجمّع من تقارير معتمدة'
              else
                'معتمد',
            ],
          ),
          footer: (context) => officialReportFooter(
            context,
            font: regular,
          ),
          build: (_) => [
            if (!municipalityReport) ...[
              table(
                ['المجموعة', 'الوردية', 'معد التقرير'],
                [
                  [
                    value('groupName'),
                    value('shift'),
                    value('reporterName'),
                  ].map((v) => v.isEmpty ? '—' : v).toList(),
                ],
              ),
            ] else ...[
              text(
                'المجموعات المشاركة: ${rows.map((r) => r['groupId']).toSet().length}',
                strong: true,
              ),
              text('مجموعات لم ترسل تقريرها: ${missingGroups ?? 'غير متاح'}'),
            ],
            pw.SizedBox(height: 9),
            pw.Row(
              children: [
                metric('الحضور', DailyReportData.count(report['attendance'])),
                metric('الغياب', DailyReportData.count(report['absence']), absence: true),
                metric('الإجازات وأسباب أخرى', leaves),
                metric(
                  'النقلات المكتملة',
                  DailyReportData.count(report['trips']),
                ),
              ],
            ),
            for (final warning in warnings) ...[
              pw.SizedBox(height: 5),
              text(warning, size: 8, color: PdfColors.orange800),
            ],
            pw.NewPage(freeSpace: 150),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(child: distribution(
              'توزيع الحضور المسجل',
              [
                DailyReportData.count(report['attendance']),
                DailyReportData.count(report['absence']),
                leaves,
              ],
              ['حضور', 'غياب', 'إجازات وأسباب أخرى'],
              'المقام: الحضور + الغياب + الإجازات والأسباب الأخرى؛ فئات منفصلة. الأيام غير المسجلة خارج المقام.',
              circular: true,
                )),
                pw.SizedBox(width: 8),
                pw.Expanded(child: distribution(
              'حالة النقلات',
              [
                DailyReportData.count(report['trips']),
                DailyReportData.count(source['activeTrips']),
                DailyReportData.count(source['cancelledTrips']),
              ],
              ['مكتملة', 'جارية', 'ملغاة'],
              'المقام: النقلات المكتملة والجارية والملغاة المحفوظة.',
                )),
              ],
            ),
            if (municipalityReport) ...[
              pw.NewPage(freeSpace: 100),
              title('ملخص المجموعات'),
              table(
                ['المجموعة / الوردية', 'الحضور', 'الغياب', 'النقلات', 'الحالة'],
                [
                  for (final r in rows)
                    [
                      '${r['groupName'] ?? 'غير مسجل'} / ${r['shift']}',
                      ReportFormat.number(
                        DailyReportData.count(r['attendance']),
                      ),
                      ReportFormat.number(DailyReportData.count(r['absence'])),
                      ReportFormat.number(DailyReportData.count(r['trips'])),
                      DailyReportData.approved(r) ? 'معتمد' : 'مرسل غير معتمد',
                    ],
                ],
              ),
            ] else if (attendance.isNotEmpty) ...[
              pw.NewPage(freeSpace: 100),
              title('كشف الحضور'),
              table(
                ['الاسم', 'الصفة', 'الحالة', 'وقت الحضور', 'الانصراف', 'ملاحظة'],
                [
                  for (final row in attendance)
                    [
                      '${row['workerName'] ?? row['name'] ?? 'غير مسجل'}',
                      attendanceRoleLabel(row['workerRole'] ?? row['role']),
                      statuses['${row['status']}'] ?? 'غير مسجل',
                      time(row['checkInAt'] ?? row['checkInTime']),
                      time(row['checkOutAt'] ?? row['checkOutTime']),
                      '${row['notes'] ?? '—'}',
                    ],
                ],
                supervisorRows: {
                  for (final (index, row) in attendance.indexed)
                    if ((row['workerRole'] ?? row['role']) == 'group_supervisor') index,
                },
              ),
            ] else if (!municipalityReport) ...[
              pw.SizedBox(height: 7),
              text('كشف الحضور التفصيلي غير محفوظ في هذا التقرير.', size: 8),
            ],
            ...section('العمل المنفذ', [
              ('المهام المنفذة / المخطط لها', combined('workTasks')),
              ('الأعمال المكتملة', combined('completedWork')),
            ]),
            ...section('المواقع والوضع التشغيلي', [
              ('مواقع العمل', combined('workLocations')),
              ('حالة الحاويات', combined('containerStatus')),
              ('حالة المكب', combined('landfillStatus')),
            ]),
            ...section('العوائق والمقترحات', [
              ('العوائق', combined('problems')),
              ('المقترحات', combined('suggestions')),
            ]),
            if (prepared.isNotEmpty) ...[
              pw.NewPage(freeSpace: 210),
              title('الصور الميدانية'),
            ],
            for (var offset = 0; offset < prepared.length; offset += 3) ...[
              if (offset > 0) pw.NewPage(freeSpace: 180),
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  for (final photo in prepared.skip(offset).take(3))
                    pw.Expanded(
                      child: pw.Padding(
                        padding: const pw.EdgeInsets.all(5),
                        child: pw.Column(
                          children: [
                            pw.ClipRect(
                              child: pw.SizedBox(
                                width: 165,
                                height: 100,
                                child: pw.Image(
                                  pw.MemoryImage(photo.bytes),
                                  width: 165,
                                  height: 100,
                                  fit: pw.BoxFit.cover,
                                ),
                              ),
                            ),
                            pw.SizedBox(height: 5),
                            text(photo.caption, size: 7),
                          ],
                        ),
                      ),
                    ),
                  for (var i = prepared.length - offset; i < 3; i++)
                    pw.Expanded(child: pw.SizedBox()),
                ],
              ),
            ],
            if (failedPhotos > 0) text('تعذر تحميل $failedPhotos صور', size: 8),
            if (photosUnavailable)
              text(
                'تعذر التحقق من اكتمال المرفقات المحفوظة؛ قد تكون الصور جزئية.',
                size: 8,
              ),
            pw.NewPage(freeSpace: 95),
            officialReportSignatures(
              font: bold,
              roles: attendanceSignatureRoles,
            ),
          ],
        ),
      );
      return Uint8List.fromList(await doc.save());
    }

    var prepared = validPhotos;
    var bytes = await render(prepared);
    for (final quality in [75, 70]) {
      if (bytes.length <= 10 * 1024 * 1024) break;
      final smaller = <DailyWorkReportPhoto>[];
      for (final photo in prepared) {
        final compressed = await compressReportPhoto(
          photo.bytes,
          quality: quality,
        );
        smaller.add(
          DailyWorkReportPhoto(compressed ?? photo.bytes, photo.caption),
        );
      }
      prepared = smaller;
      bytes = await render(prepared);
    }
    if (bytes.length > 10 * 1024 * 1024)
      throw StateError(
        'حجم التقرير يتجاوز 10MB بعد ضغط الصور. قلل المرفقات ثم أعد المحاولة.',
      );
    return bytes;
  }
}
