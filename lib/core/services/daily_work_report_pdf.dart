import 'report_theme.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'daily_report_data.dart';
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
    pw.Widget text(String v,{double size=ReportTheme.body,bool strong=false,
      PdfColor color=ReportTheme.ink}) => pw.Text(v,textAlign:pw.TextAlign.right,
      textDirection:pw.TextDirection.rtl,overflow:pw.TextOverflow.span,
      style:pw.TextStyle(font:strong ? bold : regular,fontSize:size,color:color,lineSpacing:ReportTheme.s4));
    pw.Widget title(String v) => pw.Container(width:double.infinity,
      margin:const pw.EdgeInsets.only(top:ReportTheme.s12,bottom:ReportTheme.s8),
      padding:const pw.EdgeInsets.all(ReportTheme.s8),
      decoration:pw.BoxDecoration(color:ReportTheme.wash,borderRadius:pw.BorderRadius.circular(ReportTheme.radius)),
      child:text(v,strong:true,size:ReportTheme.section,color:ReportTheme.primary));
    List<pw.Widget> section(String heading,List<(String,String)> fields) {
      final populated=fields.where((f)=>f.$2.trim().isNotEmpty).toList();
      if(populated.isEmpty) return [];
      return [pw.NewPage(freeSpace:ReportTheme.sectionReserve),title(heading),
        for(final field in populated) ...[
          pw.NewPage(freeSpace:ReportTheme.fieldReserve),text(field.$1,strong:true,size:ReportTheme.subheading,color:ReportTheme.primary),
          pw.SizedBox(height:ReportTheme.s4),text(field.$2),pw.SizedBox(height:ReportTheme.s8),
        ]];
    }
    String combined(String key)=>rows.map((r)=>'${r[key] ?? ''}'.trim()).where((v)=>v.isNotEmpty).toSet().join('\n\n');
    pw.Widget cell(String value,{bool heading=false}) {
      final numeric=RegExp(r'^[0-9][0-9:/ .%+-]*$|^—$').hasMatch(value);
      return pw.Padding(padding:const pw.EdgeInsets.symmetric(horizontal:ReportTheme.s8,vertical:ReportTheme.s4),
        child:pw.Text(value,textDirection:numeric ? pw.TextDirection.ltr : pw.TextDirection.rtl,
          textAlign:numeric ? pw.TextAlign.center : pw.TextAlign.right,
          style:pw.TextStyle(font:heading ? bold : regular,fontSize:heading ? ReportTheme.subheading : ReportTheme.body,
            color:heading ? ReportTheme.paper : ReportTheme.ink)));
    }
    pw.Widget table(List<String> headings,List<List<String>> values) {
      final weights=ReportTheme.tableWeights(headings);
      return pw.Table(defaultVerticalAlignment:pw.TableCellVerticalAlignment.middle,
        columnWidths:{for(var i=0;i<weights.length;i++) i:pw.FlexColumnWidth(weights[weights.length-1-i])},
        border:const pw.TableBorder(horizontalInside:pw.BorderSide(color:ReportTheme.rule,width:ReportTheme.stroke),
          bottom:pw.BorderSide(color:ReportTheme.rule,width:ReportTheme.stroke)),
        children:[pw.TableRow(repeat:true,decoration:const pw.BoxDecoration(color:ReportTheme.primary),
          children:headings.reversed.map((v)=>cell(v,heading:true)).toList()),
          for(var i=0;i<values.length;i++) pw.TableRow(
            decoration:pw.BoxDecoration(color:i.isEven ? ReportTheme.paper : ReportTheme.wash),
            children:values[i].reversed.map((v)=>cell(v)).toList()),
        ]);
    }
    pw.Widget metric(String name,num? n)=>pw.Expanded(child:pw.Container(height:ReportTheme.kpiHeight,
      padding:const pw.EdgeInsets.all(ReportTheme.s8),margin:const pw.EdgeInsets.only(left:ReportTheme.s4),
      decoration:pw.BoxDecoration(color:ReportTheme.wash,borderRadius:pw.BorderRadius.circular(ReportTheme.radius)),
      child:pw.Column(mainAxisAlignment:pw.MainAxisAlignment.center,children:[
        pw.Text(ReportFormat.number(n),textDirection:pw.TextDirection.ltr,
          style:pw.TextStyle(font:bold,fontSize:ReportTheme.kpi,color:ReportTheme.primary)),
        pw.SizedBox(height:ReportTheme.s4),
        pw.Text(name,textAlign:pw.TextAlign.center,style:pw.TextStyle(font:regular,fontSize:ReportTheme.caption,color:ReportTheme.ink)),
      ])));
    final leaveCounts = [
      'specialLeave',
      'sickLeave',
      'otherAbsence',
    ].map((k) => DailyReportData.count(report[k])).toList();
    final leaves = leaveCounts.any((n) => n == null)
        ? null
        : leaveCounts.fold<int>(0, (n, v) => n + v!);
    pw.Widget distribution(
      String heading,
      List<int?> values,
      List<String> labels,
      String basis,
    ) {
      final known =
          values.every((v) => v != null) &&
          (municipalityReport
              ? rows.every(DailyReportData.complete)
              : DailyReportData.complete(report));
      final total = known ? values.fold<int>(0, (sum, v) => sum + v!) : 0;
      if(values.every((v)=>v==null)) return pw.Padding(padding:const pw.EdgeInsets.only(top:ReportTheme.s8),
        child:text('$heading: الأعداد غير مكتملة.',size:ReportTheme.caption,color:ReportTheme.muted));
      return pw.Container(
        margin: const pw.EdgeInsets.only(top: ReportTheme.s8),
        padding: const pw.EdgeInsets.all(ReportTheme.s8),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: ReportTheme.rule),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            text(heading, strong: true),
            pw.SizedBox(height: ReportTheme.s4),
            if (total > 0)
              pw.Row(
                children: [
                  for (var i = 0; i < values.length; i++)
                    if (values[i]! > 0)
                      pw.Expanded(
                        flex: values[i]!,
                        child: pw.Container(
                          height: ReportTheme.s8,
                          color: [
                            ReportTheme.primary,
                            ReportTheme.secondary,
                            ReportTheme.muted,
                          ][i],
                        ),
                      ),
                ],
              ),
            pw.SizedBox(height: ReportTheme.s4),
            pw.Wrap(
              spacing: ReportTheme.s12,
              runSpacing: ReportTheme.s4,
              children: [
                for (var i = 0; i < values.length; i++)
                  pw.Row(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      text('${labels[i]}: ', size: ReportTheme.caption),
                      pw.Text(
                        '${ReportFormat.number(values[i])} (${RatioMath.display(known ? RatioMath.percent(values[i], total) : null)})',
                        textDirection: pw.TextDirection.ltr,
                        style: pw.TextStyle(font: regular, fontSize: ReportTheme.caption),
                      ),
                    ],
                  ),
              ],
            ),
            text(basis, size: ReportTheme.caption),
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
      'present': 'حاضر',
      'absent': 'غائب',
      'sick_leave': 'إجازة مرضية',
      'permission': 'إجازة خاصة',
      'special_leave': 'إجازة خاصة',
      'leave': 'إجازة',
      'excused_absence': 'غياب بعذر',
      'unexcused_absence': 'غياب دون عذر',
      'external_task': 'مهمة خارجية',
    };
    final attendance = source['attendanceRows'];
    final issuedAt =
        DailyReportData.date(report['approvedAt']) ??
        DailyReportData.date(report['submittedAt']) ??
        DateTime.now();
    final number = value('officialReportNumber');
    final displayWarnings=warnings.where((v)=>!v.startsWith('حالة التقرير:')).toList();
    const fieldLabels={'workTasks':'المهام','completedWork':'الأعمال المكتملة','workLocations':'مواقع العمل',
      'containerStatus':'حالة الحاويات','landfillStatus':'حالة المكب','problems':'العوائق','suggestions':'المقترحات'};
    final missingFields=[for(final entry in fieldLabels.entries) if(combined(entry.key).isEmpty) entry.value];
    pw.Widget photoRow(List<DailyWorkReportPhoto> prepared,int offset) => pw.Row(
      crossAxisAlignment:pw.CrossAxisAlignment.start,children:[
        for(var index=offset;index<offset+2 && index<prepared.length;index++)
          pw.Expanded(child:pw.Padding(padding:const pw.EdgeInsets.all(ReportTheme.s4),
            child:pw.Column(children:[
              pw.Container(decoration:pw.BoxDecoration(border:pw.Border.all(color:ReportTheme.rule,width:ReportTheme.stroke),
                  borderRadius:pw.BorderRadius.circular(ReportTheme.radius)),
                child:pw.ClipRRect(horizontalRadius:ReportTheme.radius,verticalRadius:ReportTheme.radius,
                  child:pw.Image(pw.MemoryImage(prepared[index].bytes),width:ReportTheme.photoWidth,
                    height:ReportTheme.photoHeight,fit:pw.BoxFit.cover))),
              pw.SizedBox(height:ReportTheme.s4),
              text(prepared[index].caption.length>ReportTheme.captionInlineLimit
                ? 'الصورة ${index+1} — التفاصيل في سجل الصور'
                : prepared[index].caption.replaceFirst(' • ','\n'),size:ReportTheme.caption),
            ]))),
        if(offset+1==prepared.length) pw.Expanded(child:pw.SizedBox()),
      ]);
    Future<Uint8List> render(List<DailyWorkReportPhoto> prepared) async {
      final doc = pw.Document();
      doc.addPage(
        pw.MultiPage(
          maxPages: 500,
          pageTheme: pw.PageTheme(
            pageFormat: PdfPageFormat.a4,
            margin: ReportTheme.pageMargin,
            textDirection: pw.TextDirection.rtl,
            theme: pw.ThemeData.withFont(
              base: regular,
              bold: bold,
              fontFallback: [symbols],
            ),
            buildForeground: draft
                ? (_) => pw.Center(
                    child: pw.Transform.rotate(
                      angle: ReportTheme.watermarkAngle,
                      child: pw.Opacity(
                        opacity: ReportTheme.watermarkOpacity,
                        child: text(
                          'مسودة — غير معتمد',
                          size: ReportTheme.watermarkSize,
                          strong: true,
                          color: ReportTheme.primary,
                        ),
                      ),
                    ),
                  )
                : null,
          ),
          header: (context) => officialReportHeader(
            compact:context.pageNumber>1,
            status:value('status'),
            notice:displayWarnings.isEmpty ? '' : displayWarnings.length==1 ? displayWarnings.first : 'توجد ${displayWarnings.length} ملاحظات؛ التفاصيل في نهاية التقرير.',
            regular: regular,
            bold: bold,
            title: municipalityReport
                ? 'تقرير الأعمال اليومي للبلدية'
                : 'تقرير الأعمال اليومي للمجموعة',
            issuedAt: issuedAt,
            municipality: municipality,
            council: council,
            municipalityLogo: logo('report_municipality_logo_base64'),
            councilLogo: logo('report_council_logo_base64'),
            unicefLogo: logo('report_unicef_logo_base64'),
            reportNumber: draft ? '' : number,
            details: ['${ReportFormat.weekday(day)} ${ReportFormat.date(day)}'],
          ),
          footer: (context) => officialReportFooter(
            context,
            font: regular,
            note:draft ? 'مسودة — غير معتمد' : '',
            showTimeZone:true,reportNumber:draft ? '' : number,
          ),
          build: (_) => [
            if (!municipalityReport) ...[
              table(
                ['المجموعة', 'الوردية', 'الدورة'],
                [
                  [
                    value('groupName'),
                    value('shift'),
                    value('cycleName'),
                  ].map((v) => v.isEmpty ? 'غير مسجل' : v).toList(),
                ],
              ),
              pw.SizedBox(height: ReportTheme.s8),
              table(
                ['معد التقرير', 'البلدية', 'الحالة'],
                [
                  [
                    value('reporterName'),
                    municipality,
                    ReportTheme.statusLabel(value('status')),
                  ].map((v) => v.isEmpty ? 'غير مسجل' : v).toList(),
                ],
              ),
            ] else ...[
              text(
                'المجموعات المشاركة: ${rows.map((r) => r['groupId']).toSet().length}',
                strong: true,
              ),
              text('مجموعات لم ترسل تقريرها: ${missingGroups ?? '—'}'),
            ],
            pw.SizedBox(height: ReportTheme.s8),
            pw.Row(
              children: [
                metric('الحضور', DailyReportData.count(report['attendance'])),
                metric('الغياب', DailyReportData.count(report['absence'])),
                metric('الإجازات وأسباب أخرى', leaves),
                metric(
                  'النقلات المكتملة',
                  DailyReportData.count(report['trips']),
                ),
                metric('الصور المعروضة',photosUnavailable ? null : prepared.length),
                if(municipalityReport) metric('المجموعات المشاركة',rows.map((r)=>r['groupId']).toSet().length),
              ],
            ),
            distribution(
              'توزيع الحضور المسجل',
              [
                DailyReportData.count(report['attendance']),
                DailyReportData.count(report['absence']),
                leaves,
              ],
              ['حضور', 'غياب', 'إجازات وأسباب أخرى'],
              'المقام: الحضور + الغياب + الإجازات والأسباب الأخرى؛ فئات منفصلة. الأيام غير المسجلة خارج المقام.',
            ),
            distribution(
              'حالة النقلات',
              [
                DailyReportData.count(report['trips']),
                DailyReportData.count(source['activeTrips']),
                DailyReportData.count(source['cancelledTrips']),
              ],
              ['مكتملة', 'جارية', 'ملغاة'],
              'المقام: النقلات المكتملة والجارية والملغاة المحفوظة.',
            ),
            if (municipalityReport) ...[
              pw.NewPage(freeSpace: ReportTheme.sectionReserve),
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
            ] else if (attendance is List && attendance.isNotEmpty) ...[
              pw.NewPage(freeSpace: ReportTheme.sectionReserve),
              title('كشف الحضور'),
              table(
                ['اسم العامل', 'الحالة', 'الحضور', 'الانصراف', 'ملاحظة'],
                [
                  for (final row in attendance.whereType<Map>())
                    [
                      '${row['workerName'] ?? row['name'] ?? 'غير مسجل'}',
                      statuses['${row['status']}'] ?? 'غير مسجل',
                      time(row['checkInAt'] ?? row['checkInTime']),
                      time(row['checkOutAt'] ?? row['checkOutTime']),
                      '${row['notes'] ?? '—'}',
                    ],
                ],
              ),
            ] else if (!municipalityReport) ...[
              pw.SizedBox(height: ReportTheme.s8),
              text('كشف الحضور التفصيلي غير محفوظ في هذا التقرير.', size: ReportTheme.caption),
            ],
            ...section('01 العمل المنفذ', [
              ('المهام المنفذة / المخطط لها', combined('workTasks')),
              ('الأعمال المكتملة', combined('completedWork')),
            ]),
            ...section('02 المواقع والوضع التشغيلي', [
              ('مواقع العمل', combined('workLocations')),
              ('حالة الحاويات', combined('containerStatus')),
              ('حالة المكب', combined('landfillStatus')),
            ]),
            ...section('03 العوائق والمقترحات', [
              ('العوائق', combined('problems')),
              ('المقترحات', combined('suggestions')),
            ]),
            if(prepared.isNotEmpty) ...[
              pw.Container(decoration:const pw.BoxDecoration(color:ReportTheme.paper),
                child:pw.Column(children:[title('04 الصور الميدانية'),photoRow(prepared,0)])),
              for(var offset=2;offset<prepared.length;offset+=2) photoRow(prepared,offset),
              for(var index=0;index<prepared.length;index++)
                if(prepared[index].caption.length>ReportTheme.captionInlineLimit)
                  ...section('بيانات الصورة ${index+1}',[('التوثيق',prepared[index].caption)]),
            ] else text('لا توجد صور موثقة',size:ReportTheme.caption),
            if(source['photos'] is List) text('المرفقات المحفوظة: ${(source['photos'] as List).length} • الصور المعروضة: ${prepared.length}',size:ReportTheme.caption),
            if(failedPhotos>0) text('تعذر تحميل $failedPhotos صور',size:ReportTheme.caption,color:ReportTheme.warning),
            if(photosUnavailable) text('تعذر التحقق من اكتمال المرفقات المحفوظة؛ قد تكون الصور جزئية.',size:ReportTheme.caption,color:ReportTheme.warning),
            if(missingFields.isNotEmpty) ...[pw.SizedBox(height:ReportTheme.s8),
              text('لم تُسجل: ${missingFields.join('، ')}',size:ReportTheme.caption,color:ReportTheme.muted)],
            if(displayWarnings.isNotEmpty) ...[
              pw.SizedBox(height:ReportTheme.s8),
              text('ملاحظات استكمال التقرير',strong:true,size:ReportTheme.subheading,color:ReportTheme.primary),
              pw.SizedBox(height:ReportTheme.s4),
              for(final warning in displayWarnings) text('• $warning',size:ReportTheme.caption),
            ],
            officialReportSignatures(font:bold,
              roles:municipalityReport ? attendanceSignatureRoles.skip(1).toList() : attendanceSignatureRoles,
              showStamp:!draft && DailyReportData.approved(report),
              names:municipalityReport ? const [] : [value('reporterName'),'',value('approvedByName')],
              dates:municipalityReport ? const [] : ['', '',
                draft || !DailyReportData.approved(report) || DailyReportData.date(report['approvedAt']) == null ? '' : ReportFormat.dateTime(DailyReportData.date(report['approvedAt'])!)],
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
