import 'report_format.dart';
import 'report_theme.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Shared institutional letterhead for printable reports.
pw.Widget officialReportHeader({
  required pw.Font regular,
  required pw.Font bold,
  required String title,
  required DateTime issuedAt,
  String municipality = '',
  String council = '',
  pw.ImageProvider? municipalityLogo,
  pw.ImageProvider? councilLogo,
  pw.ImageProvider? unicefLogo,
  bool english = false,
  List<String> details = const [],
  String reportNumber = '',
  bool showAllInstitutionNames = false,
}) {
  final direction = english ? pw.TextDirection.ltr : pw.TextDirection.rtl;
  final institutions = [
    (municipality.trim(), municipalityLogo),
    (council.trim(), councilLogo),
    (english ? 'UNICEF' : 'اليونيسف', unicefLogo),
  ].where((institution) {
    if (showAllInstitutionNames) return true;
    return institution.$1.isNotEmpty &&
        (institution.$1 != (english ? 'UNICEF' : 'اليونيسف') || institution.$2 != null);
  }).toList();
  final hasLogos = institutions.any((institution) => institution.$2 != null);
  final issueDate = ReportFormat.date(ReportFormat.localInstant(issuedAt));

  return pw.Directionality(
    textDirection: direction,
    child: pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 10),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Container(height: 2, color: ReportTheme.primary),
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(vertical: 8),
            decoration: const pw.BoxDecoration(
              color: ReportTheme.primarySoft,
              border: pw.Border(bottom: pw.BorderSide(color: ReportTheme.line, width: .5)),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                for (final (name, logo) in institutions)
                  pw.Expanded(
                    child: pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                      child: pw.Column(children: [
                        if (hasLogos) ...[
                          pw.SizedBox(
                            height: ReportTheme.logoHeight,
                            child: logo == null ? null : pw.Image(
                              logo,
                              width: 78,
                              height: ReportTheme.logoHeight,
                              fit: pw.BoxFit.contain,
                            ),
                          ),
                          pw.SizedBox(height: 4),
                        ],
                        pw.Text(name.isEmpty ? '—' : name, textAlign: pw.TextAlign.center,
                          style: pw.TextStyle(font: bold, fontSize: ReportTheme.institutionSize, color: ReportTheme.ink)),
                      ]),
                    ),
                  ),
              ],
            ),
          ),
          pw.SizedBox(height: 10),
          pw.Text(title, textAlign: english ? pw.TextAlign.left : pw.TextAlign.right, style: pw.TextStyle(font: bold, fontSize: ReportTheme.titleSize, color: ReportTheme.primary)),
          pw.SizedBox(height: 5),
          pw.Wrap(spacing: 14, runSpacing: 3, children: [
            if (reportNumber.isNotEmpty)
              pw.Row(mainAxisSize: pw.MainAxisSize.min, children: [
                pw.Text(english ? 'Report number: ' : 'رقم التقرير: ',
                  style: pw.TextStyle(font: regular, fontSize: ReportTheme.metadataSize, color: ReportTheme.muted)),
                pw.Directionality(textDirection: pw.TextDirection.ltr,
                  child: pw.Text(reportNumber, textDirection: pw.TextDirection.ltr,
                    style: pw.TextStyle(font: regular, fontSize: ReportTheme.metadataSize, color: ReportTheme.muted))),
              ]),
            for (final detail in [
              '${english ? 'Issue date' : 'تاريخ الإصدار'}: $issueDate',
              ...details,
            ])
              if (detail.trim().isNotEmpty)
                pw.Text(detail, style: pw.TextStyle(font: regular, fontSize: ReportTheme.metadataSize, color: ReportTheme.muted)),
          ]),
          pw.SizedBox(height: 7),
          pw.Container(height: .5, color: ReportTheme.line),
        ],
      ),
    ),
  );
}
